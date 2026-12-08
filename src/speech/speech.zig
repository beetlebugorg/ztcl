//! The core of `ztcl::speech`: a speech model from its files, and the
//! text of mono samples. It has no dependency on the interpreter, so
//! the Tcl command (`cmd.zig`) and later bindings share it.
//!
//! - `Model.load` reads `config.json`, picks the family from
//!   `model_type`, parses the safetensors header of the weights, the
//!   tokenizer, and maps the tensors of the family. The weights stay in
//!   the bytes of the caller (a read-only map of the file).
//! - `Model.transcribe` cuts the samples into chunks of at most 35 s.
//!   A cut goes at the start of the quietest window of 0.1 s in the last
//!   5 s of a chunk (`_split_audio_chunks_energy` of `transformers`).
//!   Each chunk has its features, one encoder pass, and a greedy decode
//!   from the prompt of the family.
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const st = @import("safetensors.zig");
const tok = @import("tokenizer.zig");
const feat = @import("features.zig");
const k = @import("kernels.zig");
const cohere = @import("cohere.zig");
const sound = @import("../audio/sound.zig");

pub const Error = error{ BadConfig, BadWeights, BadTokenizer, UnknownFamily, UnknownLanguage, TooShort, TooLong } || std.mem.Allocator.Error;

pub const Family = enum {
    cohere_asr_v2,

    pub fn of(model_type: []const u8) ?Family {
        if (std.mem.eql(u8, model_type, "cohere_asr_v2")) return .cohere_asr_v2;
        return null;
    }
};

/// The names of the families, for `ztcl::speech families`.
pub const families = [_][]const u8{"cohere_asr_v2"};

pub const rate = 16000;

pub const Options = struct {
    /// A language code such as "en", or null to detect the language.
    language: ?[]const u8 = null,
    /// "verbatim" or "clean".
    mode: []const u8 = "verbatim",
    threads: u32 = 1,
    /// Called before each stage with its count of multiply-adds. An
    /// error stops the work (the compute limit).
    charge: ?*const fn (ctx: ?*anyopaque, madds: usize) anyerror!void = null,
    charge_ctx: ?*anyopaque = null,
};

pub const Segment = struct {
    start: f64,
    end: f64,
    text: []u8,
};

pub const Model = struct {
    gpa: std.mem.Allocator,
    family: Family,
    file: st.File,
    tokens: tok.Tokenizer,
    mel: feat.Mel,
    net: cohere.Model,
    params: u64,
    languages: []const []const u8,

    /// `config` and `tokenizer` are the texts of the files. `weights`
    /// must stay alive until `deinit`.
    pub fn load(gpa: std.mem.Allocator, config: []const u8, tokenizer: []const u8, weights: []const u8) Error!*Model {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), config, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.BadConfig,
        };
        if (root != .object) return error.BadConfig;
        const mt = root.object.get("model_type") orelse return error.BadConfig;
        if (mt != .string) return error.BadConfig;
        const fam = Family.of(mt.string) orelse return error.UnknownFamily;
        const cfg = try cohere.configOf(root);

        const m = try gpa.create(Model);
        errdefer gpa.destroy(m);
        m.gpa = gpa;
        m.family = fam;
        m.file = try st.parse(gpa, weights);
        errdefer m.file.deinit();
        m.tokens = try tok.parse(gpa, tokenizer);
        errdefer m.tokens.deinit();
        m.mel = try feat.Mel.init(gpa, .{ .mels = @intCast(cfg.enc.mels) });
        errdefer m.mel.deinit(gpa);
        m.net = try cohere.load(gpa, cfg, &m.file);
        m.params = 0;
        var ti = m.file.tensors.valueIterator();
        while (ti.next()) |t| m.params += t.count();
        if (m.tokens.pieces.len > cfg.dec.vocab or m.tokens.id("\u{2581}") == null or m.tokens.id("<|startoftranscript|>") == null) {
            m.net.deinit();
            return error.BadTokenizer;
        }
        m.languages = &cohere_languages;
        return m;
    }

    pub fn deinit(m: *Model) void {
        const gpa = m.gpa;
        m.net.deinit();
        m.mel.deinit(gpa);
        m.tokens.deinit();
        m.file.deinit();
        gpa.destroy(m);
    }

    fn prompt(m: *const Model, buf: []u32, o: Options) Error![]u32 {
        var lang_buf: [32]u8 = undefined;
        const lang = if (o.language) |l| blk: {
            for (m.languages) |x| if (std.mem.eql(u8, x, l)) break :blk std.fmt.bufPrint(&lang_buf, "<|{s}|>", .{l}) catch unreachable;
            return error.UnknownLanguage;
        } else "<|unklang|>";
        var mode_buf: [32]u8 = undefined;
        if (!std.mem.eql(u8, o.mode, "verbatim") and !std.mem.eql(u8, o.mode, "clean")) return error.BadConfig;
        const mode = std.fmt.bufPrint(&mode_buf, "<|{s}|>", .{o.mode}) catch unreachable;
        const names = [_][]const u8{ "\u{2581}", "<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", mode, lang };
        for (names, 0..) |n, i| buf[i] = m.tokens.id(n) orelse return error.BadTokenizer;
        return buf[0..names.len];
    }

    fn charge(o: Options, madds: usize) !void {
        if (o.charge) |f| try f(o.charge_ctx, madds);
    }

    /// The text of one chunk of samples at 16 kHz.
    fn chunk(m: *const Model, gpa: std.mem.Allocator, x: []const f32, o: Options, out: *std.ArrayList(u8)) !void {
        const ctx: k.Ctx = .{ .threads = o.threads };
        const frames = m.mel.frames(x.len);
        try charge(o, frames * 300 * 128);
        const f = try m.mel.compute(gpa, x);
        defer gpa.free(f);
        try charge(o, m.net.encoderWork(frames));
        var S: usize = 0;
        const mem = try cohere.encode(&m.net, gpa, ctx, f, frames, &S);
        defer gpa.free(mem);
        var pbuf: [8]u32 = undefined;
        const p = try m.prompt(&pbuf, o);
        // A bound on the tokens: 12 for each second, and the positions of
        // the model.
        const secs = x.len / rate + 1;
        const max = @min(m.net.cfg.dec.max_pos, p.len + 12 * secs + 16);
        var dec = try cohere.Decoder.init(&m.net, gpa, ctx, mem, S, max);
        defer dec.deinit();
        var got: std.ArrayList(u32) = .empty;
        defer got.deinit(gpa);
        var next: ?u32 = null;
        for (p, 0..) |t, i| {
            try charge(o, m.net.stepWork(S, i));
            next = dec.step(t, i + 1 == p.len);
        }
        while (next) |t| {
            if (t == m.net.cfg.eos or dec.pos >= max) break;
            try got.append(gpa, t);
            try charge(o, m.net.stepWork(S, dec.pos));
            next = dec.step(t, true);
        }
        try m.tokens.decode(gpa, got.items, out);
    }

    /// The chunks of `x`, as [start, end) sample ranges.
    pub fn chunks(gpa: std.mem.Allocator, x: []const f32) ![][2]usize {
        const size = 35 * rate;
        const ctx = 5 * rate;
        const win = rate / 10;
        var list: std.ArrayList([2]usize) = .empty;
        errdefer list.deinit(gpa);
        var i: usize = 0;
        while (i < x.len) {
            if (i + size >= x.len) {
                try list.append(gpa, .{ i, x.len });
                break;
            }
            const lo = i + size - ctx;
            const hi = i + size;
            var cut = (lo + hi) / 2;
            if (hi - lo > win) {
                var best = std.math.inf(f64);
                var j: usize = 0;
                while (j < hi - lo - win) : (j += win) {
                    var e: f64 = 0;
                    for (x[lo + j ..][0..win]) |s| e += @as(f64, s) * s;
                    if (e < best) {
                        best = e;
                        cut = lo + j;
                    }
                }
            }
            cut = @max(i + 1, @min(cut, x.len));
            try list.append(gpa, .{ i, cut });
            i = cut;
        }
        return list.toOwnedSlice(gpa);
    }

    /// The segments of mono samples at 16 kHz: one for each chunk.
    pub fn transcribe(m: *const Model, gpa: std.mem.Allocator, x: []const f32, o: Options) ![]Segment {
        if (x.len > feat.max_samples) return error.TooLong;
        const cs = try chunks(gpa, x);
        defer gpa.free(cs);
        var segs: std.ArrayList(Segment) = .empty;
        errdefer {
            for (segs.items) |s| gpa.free(s.text);
            segs.deinit(gpa);
        }
        for (cs) |c| {
            var text: std.ArrayList(u8) = .empty;
            errdefer text.deinit(gpa);
            // A chunk under two frames has no features.
            if (c[1] - c[0] >= 2 * m.mel.cfg.hop) try m.chunk(gpa, x[c[0]..c[1]], o, &text);
            try segs.append(gpa, .{
                .start = @as(f64, @floatFromInt(c[0])) / rate,
                .end = @as(f64, @floatFromInt(c[1])) / rate,
                .text = try text.toOwnedSlice(gpa),
            });
        }
        return segs.toOwnedSlice(gpa);
    }
};

pub fn freeSegments(gpa: std.mem.Allocator, segs: []Segment) void {
    for (segs) |s| gpa.free(s.text);
    gpa.free(segs);
}

/// The bytes of a WAV file as mono samples at 16 kHz. The decoder and
/// the resampler are the ones of `ztcl::audio` (`audio/sound.zig`).
pub fn monoOfWav(gpa: std.mem.Allocator, bytes: []const u8) ![]f32 {
    const stereo = try sound.fromWav(gpa, bytes, rate);
    defer gpa.free(stereo);
    const mono = try gpa.alloc(f32, stereo.len / 2);
    for (mono, 0..) |*s, i| s.* = (stereo[2 * i] + stereo[2 * i + 1]) / 2;
    return mono;
}

/// Mono samples at `from` Hz to 16 kHz, with the resampler of the WAV
/// decoder (a mono WAV of f32 in memory).
pub fn resample(gpa: std.mem.Allocator, x: []const f32, from: u32) ![]f32 {
    const data = std.math.mul(usize, x.len, 4) catch return error.TooLong;
    if (data > std.math.maxInt(u32) - 36) return error.TooLong;
    const b = try gpa.alloc(u8, 44 + data);
    defer gpa.free(b);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], @intCast(36 + data), .little);
    @memcpy(b[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 3, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], from, .little);
    std.mem.writeInt(u32, b[28..32], from *% 4, .little);
    std.mem.writeInt(u16, b[32..34], 4, .little);
    std.mem.writeInt(u16, b[34..36], 32, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], @intCast(data), .little);
    @memcpy(b[44..], std.mem.sliceAsBytes(x));
    return monoOfWav(gpa, b);
}

/// The texts of the segments, joined with a space.
pub fn join(gpa: std.mem.Allocator, segs: []const Segment) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(gpa);
    for (segs) |s| {
        if (s.text.len == 0) continue;
        if (text.items.len > 0) try text.append(gpa, ' ');
        try text.appendSlice(gpa, s.text);
    }
    return text.toOwnedSlice(gpa);
}

const cohere_languages = [_][]const u8{ "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh" };

test "speech: chunks cover the samples with no gap" {
    const gpa = std.testing.allocator;
    const x = try gpa.alloc(f32, 100 * rate);
    defer gpa.free(x);
    for (x, 0..) |*s, i| s.* = if ((i / rate) % 7 == 6) 0 else 0.3;
    const cs = try Model.chunks(gpa, x);
    defer gpa.free(cs);
    try std.testing.expect(cs.len >= 3);
    var at: usize = 0;
    for (cs) |c| {
        try std.testing.expectEqual(at, c[0]);
        try std.testing.expect(c[1] - c[0] <= 35 * rate);
        at = c[1];
    }
    try std.testing.expectEqual(x.len, at);
}

test "speech: a config of another family gives an error" {
    try std.testing.expectError(error.UnknownFamily, Model.load(std.testing.allocator, "{\"model_type\":\"bert\"}", "{}", ""));
    try std.testing.expectError(error.BadConfig, Model.load(std.testing.allocator, "{\"model_type\":\"cohere_asr_v2\"}", "{}", ""));
    try std.testing.expectError(error.BadConfig, Model.load(std.testing.allocator, "[", "{}", ""));
}
