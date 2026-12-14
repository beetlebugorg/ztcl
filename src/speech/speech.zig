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
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const st = @import("safetensors.zig");
const tok = @import("tokenizer.zig");
const feat = @import("features.zig");
const k = @import("kernels.zig");
const cohere = @import("cohere.zig");
const whisper = @import("whisper.zig");
const align_mod = @import("align.zig");
const sound = @import("../audio/sound.zig");
const thread = @import("../thread.zig");

pub const Error = error{ BadConfig, BadWeights, BadTokenizer, UnknownFamily, UnknownLanguage, TooShort, TooLong } || std.mem.Allocator.Error;

pub const Family = enum {
    cohere_asr_v2,
    whisper,

    pub fn of(model_type: []const u8) ?Family {
        return std.meta.stringToEnum(Family, model_type);
    }
};

/// The names of the families, for `ztcl::speech families`.
pub const families = [_][]const u8{ "cohere_asr_v2", "whisper" };

pub const rate = 16000;

/// The lead in log-probability of a class of the CTC head that is not a
/// label (`partialText`).
const dead_gap = 100;

/// The class of one frame of log-probabilities of the CTC head that
/// leads. One class of the head of Cohere Transcribe 2 nano has a logit
/// far above all others at each frame (about 550 in the log-probability).
/// It is not a label, so a frame skips a class that leads the next one by
/// more than `dead_gap`.
fn bestLabel(row: []const f32) u32 {
    var best: u32 = 0;
    var next: u32 = 1;
    if (row[1] > row[0]) std.mem.swap(u32, &best, &next);
    for (row[2..], 2..) |v, i| {
        if (v > row[best]) {
            next = best;
            best = @intCast(i);
        } else if (v > row[next]) next = @intCast(i);
    }
    return if (row[best] - row[next] > dead_gap) next else best;
}

/// The time of each stage of the passes of a `transcribe`, in
/// nanoseconds. The caller of `Options.times` reads it.
pub const Times = struct {
    features: u64 = 0,
    encoder: u64 = 0,
    decoder: u64 = 0,
};

fn lap(t: *i96) u64 {
    const now = thread.nowNs();
    defer t.* = now;
    return @intCast(@max(0, now - t.*));
}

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
    /// Time each word. It needs a model with a word head and an
    /// alignment tokenizer (`Model.setAligner`), and `fold`.
    words: bool = false,
    /// Writes the normalized form of one word into `out` (the case fold
    /// and the removal of punctuation of the alignment tokenizer), or
    /// nothing for a word of punctuation only. The core has no Unicode
    /// tables, so the caller gives this (`fold.zig`).
    fold: ?*const fn (gpa: std.mem.Allocator, word: []const u8, out: *std.ArrayList(u8)) anyerror!void = null,
    /// Whisper: a pass encodes only the frames of the audio and 2 s of
    /// silence (`whisper.framesFor`), in place of 30 s. It is up to 10
    /// times faster for a short clip, but the text can change, so it is
    /// for partial texts only. A Cohere model ignores it.
    audio_ctx: bool = false,
    /// Adds the time of each stage here, when set.
    times: ?*Times = null,
};

pub const Word = struct {
    start: f64,
    end: f64,
    text: []u8,
};

pub const Segment = struct {
    start: f64,
    end: f64,
    text: []u8,
    /// The timed words, with `Options.words`; else empty.
    words: []Word = &.{},
};

const Net = union(Family) {
    cohere_asr_v2: struct { net: cohere.Model, mel: feat.Mel },
    whisper: whisper.Model,
};

pub const Model = struct {
    gpa: std.mem.Allocator,
    family: Family,
    file: st.File,
    tokens: tok.Tokenizer,
    aligner: ?tok.Tokenizer,
    net: Net,
    params: u64,
    languages: []const []const u8,
    /// True after `quantize`.
    int8: bool = false,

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

        const m = try gpa.create(Model);
        errdefer gpa.destroy(m);
        m.gpa = gpa;
        m.family = fam;
        // Check the config before the weights.
        switch (fam) {
            .cohere_asr_v2 => _ = try cohere.configOf(root),
            .whisper => _ = try whisper.configOf(root),
        }
        m.file = try st.parse(gpa, weights);
        errdefer m.file.deinit();
        m.tokens = try tok.parse(gpa, tokenizer);
        errdefer m.tokens.deinit();
        m.aligner = null;
        switch (fam) {
            .cohere_asr_v2 => {
                const cfg = try cohere.configOf(root);
                var mel = try feat.Mel.init(gpa, .{ .mels = @intCast(cfg.enc.mels) });
                errdefer mel.deinit(gpa);
                m.net = .{ .cohere_asr_v2 = .{ .net = try cohere.load(gpa, cfg, &m.file), .mel = mel } };
                m.languages = &cohere_languages;
            },
            .whisper => {
                const cfg = try whisper.configOf(root);
                m.net = .{ .whisper = try whisper.load(gpa, cfg, &m.file) };
                m.languages = try whisperLanguages(&m.tokens);
            },
        }
        errdefer m.freeNet();
        m.params = 0;
        m.int8 = false;
        var ti = m.file.tensors.valueIterator();
        while (ti.next()) |t| m.params += t.count();
        const vocab = switch (m.net) {
            .cohere_asr_v2 => |*c| c.net.cfg.dec.vocab,
            .whisper => |*w| w.cfg.vocab,
        };
        if (m.tokens.pieces.len > vocab or m.tokens.id("<|startoftranscript|>") == null) return error.BadTokenizer;
        if (fam == .cohere_asr_v2 and m.tokens.id("\u{2581}") == null) return error.BadTokenizer;
        return m;
    }

    /// Turns the big weight matrices into int8 with a scale for each row
    /// (`kernels.quantizeAll`). The int8 copies live in the arena of the
    /// net. The small matrices still point into the weights.
    pub fn quantize(m: *Model) error{OutOfMemory}!void {
        switch (m.net) {
            .cohere_asr_v2 => |*c| try k.quantizeAll(c.net.arena.allocator(), &c.net),
            .whisper => |*w| try k.quantizeAll(w.arena.allocator(), w),
        }
        m.int8 = true;
    }

    fn freeNet(m: *Model) void {
        switch (m.net) {
            .cohere_asr_v2 => |*c| {
                c.net.deinit();
                c.mel.deinit(m.gpa);
            },
            .whisper => |*w| {
                if (m.languages.len > 0) m.gpa.free(m.languages);
                w.deinit();
            },
        }
    }

    /// Sets the alignment tokenizer (the text of
    /// `alignment_tokenizer/tokenizer.json`) for the word times.
    pub fn setAligner(m: *Model, text: []const u8) Error!void {
        const t = try tok.parse(m.gpa, text);
        if (m.aligner) |*old| old.deinit();
        m.aligner = t;
    }

    /// True when the model can time words.
    pub fn canTimeWords(m: *const Model) bool {
        if (m.aligner == null) return false;
        return switch (m.net) {
            .cohere_asr_v2 => |*c| c.net.ctc != null,
            .whisper => false,
        };
    }

    pub fn deinit(m: *Model) void {
        const gpa = m.gpa;
        if (m.aligner) |*a| a.deinit();
        m.freeNet();
        m.tokens.deinit();
        m.file.deinit();
        gpa.destroy(m);
    }

    fn charge(o: Options, madds: usize) !void {
        if (o.charge) |f| try f(o.charge_ctx, madds);
    }

    /// The text of one chunk of samples at 16 kHz.
    fn chunk(m: *const Model, gpa: std.mem.Allocator, x: []const f32, o: Options, out: *std.ArrayList(u8), words: *std.ArrayList(Word)) !void {
        var got: std.ArrayList(u32) = .empty;
        defer got.deinit(gpa);
        var lp: ?[]f32 = null;
        defer if (lp) |b| gpa.free(b);
        switch (m.net) {
            .cohere_asr_v2 => |*c| try m.cohereChunk(&c.net, &c.mel, gpa, x, o, &got, if (o.words) &lp else null),
            .whisper => |*w| try m.whisperChunk(w, gpa, x, o, &got),
        }
        const start = out.items.len;
        try m.tokens.decode(gpa, got.items, out);
        if (o.words) if (lp) |p| try m.timeWords(gpa, out.items[start..], p, x.len, o, words);
    }

    /// The words of `text` with their times in seconds from the start of
    /// the chunk, from the CTC log-probabilities `lp` (S x V).
    fn timeWords(m: *const Model, gpa: std.mem.Allocator, text: []const u8, lp: []const f32, samples: usize, o: Options, words: *std.ArrayList(Word)) !void {
        const fold = o.fold orelse return;
        const al = &(m.aligner orelse return);
        const net = &m.net.cohere_asr_v2.net;
        const V = net.cfg.ctc_vocab;
        const S = lp.len / V;
        const blank = al.id("\u{2581}") orelse return;
        // The labels of each word, in order.
        var labels: std.ArrayList(u32) = .empty;
        defer labels.deinit(gpa);
        var bounds: std.ArrayList([3]usize) = .empty; // word start, end in text, label count
        defer bounds.deinit(gpa);
        var norm: std.ArrayList(u8) = .empty;
        defer norm.deinit(gpa);
        var it = std.mem.tokenizeAny(u8, text, " \t\n");
        while (it.next()) |w| {
            norm.clearRetainingCapacity();
            try norm.appendSlice(gpa, "\u{2581}");
            try fold(gpa, w, &norm);
            if (norm.items.len == 3) continue;
            const before = labels.items.len;
            try al.encode(gpa, norm.items, &labels);
            var j = before;
            while (j < labels.items.len) {
                if (labels.items[j] == blank or labels.items[j] >= V) _ = labels.orderedRemove(j) else j += 1;
            }
            const n = labels.items.len - before;
            if (n == 0) continue;
            const at = @intFromPtr(w.ptr) - @intFromPtr(text.ptr);
            try bounds.append(gpa, .{ at, at + w.len, n });
        }
        if (labels.items.len == 0) return;
        // Each frame two times when the frames are too few.
        var repeats: usize = 0;
        for (1..labels.items.len) |i| {
            if (labels.items[i] == labels.items[i - 1]) repeats += 1;
        }
        const split: usize = if (S >= labels.items.len + repeats) 1 else if (2 * S >= labels.items.len + repeats) 2 else return;
        var probs = lp;
        var owned: ?[]f32 = null;
        defer if (owned) |b| gpa.free(b);
        if (split == 2) {
            const b = try gpa.alloc(f32, 2 * lp.len);
            for (0..S) |t| {
                @memcpy(b[2 * t * V ..][0..V], lp[t * V ..][0..V]);
                @memcpy(b[(2 * t + 1) * V ..][0..V], lp[t * V ..][0..V]);
            }
            owned = b;
            probs = b;
        }
        try charge(o, S * split * labels.items.len * 6);
        const spans = try align_mod.forced(gpa, probs, S * split, V, labels.items, blank);
        defer gpa.free(spans);
        // A CTC frame is `sub / split` feature frames of 10 ms.
        const sub: usize = @as(usize, 1) << @intCast(net.cfg.enc.sub_layers);
        const step = sub / split;
        const hop = 160.0 / @as(f64, rate);
        const last = samples / 160;
        var li: usize = 0;
        for (bounds.items) |b| {
            const first = spans[li];
            const end = spans[li + b[2] - 1];
            li += b[2];
            try words.append(gpa, .{
                .start = @as(f64, @floatFromInt(first[0] * step)) * hop,
                .end = @as(f64, @floatFromInt(@min(end[1] * step, last))) * hop,
                .text = try gpa.dupe(u8, text[b[0]..b[1]]),
            });
        }
    }

    fn cohereChunk(m: *const Model, net: *const cohere.Model, mel: *const feat.Mel, gpa: std.mem.Allocator, x: []const f32, o: Options, got: *std.ArrayList(u32), ctc: ?*?[]f32) !void {
        const ctx: k.Ctx = .{ .threads = o.threads };
        if (x.len < 2 * mel.cfg.hop) return;
        const frames = mel.frames(x.len);
        var clock = thread.nowNs();
        try charge(o, frames * 300 * 128);
        const f = try mel.compute(gpa, x);
        if (o.times) |t| t.features += lap(&clock);
        defer gpa.free(f);
        try charge(o, net.encoderWork(frames));
        var S: usize = 0;
        if (ctc != null and net.ctc != null) try charge(o, (frames >> @intCast(net.cfg.enc.sub_layers)) * net.cfg.ctc_vocab * net.cfg.enc.hidden);
        const mem = try cohere.encode(net, gpa, ctx, f, frames, &S, ctc, false);
        defer gpa.free(mem);
        if (o.times) |t| t.encoder += lap(&clock);
        defer if (o.times) |t| {
            t.decoder += lap(&clock);
        };
        var pbuf: [8]u32 = undefined;
        const p = try m.coherePrompt(&pbuf, o);
        // A bound on the tokens: 12 for each second, and the positions of
        // the model.
        const secs = x.len / rate + 1;
        const max = @min(net.cfg.dec.max_pos, p.len + 12 * secs + 16);
        var dec = try cohere.Decoder.init(net, gpa, ctx, mem, S, max);
        defer dec.deinit();
        var next: ?u32 = null;
        for (p, 0..) |t, i| {
            try charge(o, net.stepWork(S, i));
            next = dec.step(t, i + 1 == p.len);
        }
        while (next) |t| {
            if (t == net.cfg.eos or dec.pos >= max) break;
            try got.append(gpa, t);
            try charge(o, net.stepWork(S, dec.pos));
            next = dec.step(t, true);
        }
    }

    /// True when `partialText` works: a Cohere model with a CTC head
    /// and an alignment tokenizer, or a Whisper model.
    pub fn canPartial(m: *const Model) bool {
        return switch (m.net) {
            .cohere_asr_v2 => |*c| c.net.ctc != null and m.aligner != null,
            .whisper => true,
        };
    }

    /// A text of at most one chunk of samples for a partial result, which
    /// is faster than `transcribe` and rougher. Cohere: from the CTC head
    /// at block 8 of the encoder, with no later block and no decoder; the
    /// text has no case and no punctuation. Whisper: a pass over the
    /// frames of the audio only (`Options.audio_ctx`). `transcribe` gives
    /// the text of record.
    pub fn partialText(m: *const Model, gpa: std.mem.Allocator, x: []const f32, o: Options, out: *std.ArrayList(u8)) !void {
        if (!m.canPartial()) return error.UnknownFamily;
        if (x.len > m.chunkSize()) return error.TooLong;
        if (m.family == .whisper) {
            var q = o;
            q.audio_ctx = true;
            const segs = try m.transcribe(gpa, x, q);
            defer freeSegments(gpa, segs);
            for (segs) |sg| try out.appendSlice(gpa, sg.text);
            return;
        }
        const c = &m.net.cohere_asr_v2;
        const net = &c.net;
        if (x.len < 2 * c.mel.cfg.hop) return;
        const ctx: k.Ctx = .{ .threads = o.threads };
        const frames = c.mel.frames(x.len);
        try charge(o, frames * 300 * 128);
        const f = try c.mel.compute(gpa, x);
        defer gpa.free(f);
        try charge(o, net.encoderWork(frames) / net.cfg.enc.layers * (net.cfg.ctc_layer.? + 1) + (frames >> @intCast(net.cfg.enc.sub_layers)) * net.cfg.ctc_vocab * net.cfg.enc.hidden);
        var S: usize = 0;
        var lp: ?[]f32 = null;
        defer if (lp) |b| gpa.free(b);
        const mem = try cohere.encode(net, gpa, ctx, f, frames, &S, &lp, true);
        gpa.free(mem);
        const p = lp orelse return error.OutOfMemory;
        const V = net.cfg.ctc_vocab;
        const al = &m.aligner.?;
        const blank = al.id("\u{2581}") orelse return error.BadTokenizer;
        var ids: std.ArrayList(u32) = .empty;
        defer ids.deinit(gpa);
        var prev: u32 = blank;
        for (0..S) |t| {
            const row = p[t * V ..][0..V];
            const best = bestLabel(row);
            if (best != prev and best != blank) try ids.append(gpa, best);
            prev = best;
        }
        try al.decode(gpa, ids.items, out);
    }

    fn coherePrompt(m: *const Model, buf: []u32, o: Options) Error![]u32 {
        var lang_buf: [32]u8 = undefined;
        const lang = if (o.language) |l| try m.langToken(&lang_buf, l) else "<|unklang|>";
        var mode_buf: [32]u8 = undefined;
        if (!std.mem.eql(u8, o.mode, "verbatim") and !std.mem.eql(u8, o.mode, "clean")) return error.BadConfig;
        const mode = std.fmt.bufPrint(&mode_buf, "<|{s}|>", .{o.mode}) catch unreachable;
        const names = [_][]const u8{ "\u{2581}", "<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", mode, lang };
        for (names, 0..) |n, i| buf[i] = m.tokens.id(n) orelse return error.BadTokenizer;
        return buf[0..names.len];
    }

    fn langToken(m: *const Model, buf: []u8, l: []const u8) Error![]const u8 {
        for (m.languages) |x| if (std.mem.eql(u8, x, l)) return std.fmt.bufPrint(buf, "<|{s}|>", .{l}) catch error.UnknownLanguage;
        return error.UnknownLanguage;
    }

    fn whisperChunk(m: *const Model, net: *const whisper.Model, gpa: std.mem.Allocator, x: []const f32, o: Options, got: *std.ArrayList(u32)) !void {
        const ctx: k.Ctx = .{ .threads = o.threads };
        if (x.len < 1600) return;
        var clock = thread.nowNs();
        const fr = if (o.audio_ctx) whisper.framesFor(x.len) else whisper.frames;
        try charge(o, net.encoderWork(fr));
        const f = try whisper.features(net, gpa, x, fr);
        defer gpa.free(f);
        if (o.times) |t| t.features += lap(&clock);
        const mem = try whisper.encode(net, gpa, ctx, f);
        defer gpa.free(mem);
        if (o.times) |t| t.encoder += lap(&clock);
        defer if (o.times) |t| {
            t.decoder += lap(&clock);
        };
        const tk = &m.tokens;
        const sot = tk.id("<|startoftranscript|>").?;
        const eos = net.cfg.eos;
        const first_lang = tk.id("<|en|>") orelse return error.BadTokenizer;
        const transcribe_id = tk.id("<|transcribe|>") orelse return error.BadTokenizer;
        const no_ts = tk.id("<|notimestamps|>") orelse return error.BadTokenizer;
        const secs = x.len / rate + 1;
        var dec = try whisper.Decoder.init(net, gpa, ctx, mem, 4 + 12 * secs + 16);
        defer dec.deinit();
        try charge(o, net.stepWork(fr, 0));
        var lang: u32 = undefined;
        if (o.language) |l| {
            var buf: [32]u8 = undefined;
            lang = tk.id(try m.langToken(&buf, l)) orelse return error.UnknownLanguage;
            dec.step(sot, false);
        } else {
            // The language with the largest logit after the start token.
            dec.step(sot, true);
            lang = dec.best(first_lang, transcribe_id - 1, null);
        }
        for ([_]u32{ lang, transcribe_id, no_ts }, 0..) |t, i| {
            try charge(o, net.stepWork(fr, dec.pos));
            dec.step(t, i == 2);
        }
        while (dec.pos < dec.max) {
            const t = dec.best(0, eos, eos);
            if (t == eos) break;
            try got.append(gpa, t);
            try charge(o, net.stepWork(fr, dec.pos));
            dec.step(t, true);
        }
    }

    fn chunkSize(m: *const Model) usize {
        return switch (m.net) {
            .cohere_asr_v2 => 35 * rate,
            .whisper => whisper.chunk_samples,
        };
    }

    /// The chunks of `x`, as [start, end) sample ranges.
    pub fn chunks(gpa: std.mem.Allocator, x: []const f32, size: usize) ![][2]usize {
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
        const cs = try chunks(gpa, x, m.chunkSize());
        defer gpa.free(cs);
        var segs: std.ArrayList(Segment) = .empty;
        errdefer {
            freeList(gpa, segs.items);
            segs.deinit(gpa);
        }
        for (cs) |c| {
            var text: std.ArrayList(u8) = .empty;
            errdefer text.deinit(gpa);
            var words: std.ArrayList(Word) = .empty;
            errdefer {
                for (words.items) |w| gpa.free(w.text);
                words.deinit(gpa);
            }
            try m.chunk(gpa, x[c[0]..c[1]], o, &text, &words);
            const off = @as(f64, @floatFromInt(c[0])) / rate;
            for (words.items) |*w| {
                w.start += off;
                w.end += off;
            }
            try segs.ensureUnusedCapacity(gpa, 1);
            const t = try text.toOwnedSlice(gpa);
            segs.appendAssumeCapacity(.{
                .start = off,
                .end = @as(f64, @floatFromInt(c[1])) / rate,
                .text = t,
                .words = words.toOwnedSlice(gpa) catch |e| {
                    gpa.free(t);
                    return e;
                },
            });
        }
        return segs.toOwnedSlice(gpa);
    }
};

fn freeList(gpa: std.mem.Allocator, segs: []Segment) void {
    for (segs) |s| {
        gpa.free(s.text);
        for (s.words) |w| gpa.free(w.text);
        gpa.free(s.words);
    }
}

pub fn freeSegments(gpa: std.mem.Allocator, segs: []Segment) void {
    freeList(gpa, segs);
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

/// The language codes of the tokens `<|xx|>` from `<|en|>` to the token
/// before `<|transcribe|>`, the order of Whisper.
fn whisperLanguages(t: *const tok.Tokenizer) Error![]const []const u8 {
    const lo = t.id("<|en|>") orelse return error.BadTokenizer;
    const hi = t.id("<|transcribe|>") orelse return error.BadTokenizer;
    if (hi <= lo + 1 or hi - lo > 1000) return error.BadTokenizer;
    // `<|translate|>` is before `<|transcribe|>`.
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(t.arena.child_allocator);
    for (lo..hi) |i| {
        const p = t.pieces[i];
        if (p.len < 5 or p.len > 12 or !std.mem.startsWith(u8, p, "<|") or !std.mem.endsWith(u8, p, "|>")) continue;
        if (std.mem.eql(u8, p, "<|translate|>")) continue;
        try list.append(t.arena.child_allocator, p[2 .. p.len - 2]);
    }
    return list.toOwnedSlice(t.arena.child_allocator);
}

const cohere_languages = [_][]const u8{ "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh" };

test "speech: a frame of the CTC head skips a class that leads by far" {
    try std.testing.expectEqual(@as(u32, 2), bestLabel(&.{ -9, -3, -1, -7 }));
    try std.testing.expectEqual(@as(u32, 0), bestLabel(&.{ -1, -3, -2 }));
    try std.testing.expectEqual(@as(u32, 1), bestLabel(&.{ -2, -1 }));
    // Class 3 leads by 550: the next class wins.
    try std.testing.expectEqual(@as(u32, 1), bestLabel(&.{ -650, -550, -560, 0 }));
    try std.testing.expectEqual(@as(u32, 3), bestLabel(&.{ -2, -550, -560, -1 }));
}

test "speech: chunks cover the samples with no gap" {
    const gpa = std.testing.allocator;
    const x = try gpa.alloc(f32, 100 * rate);
    defer gpa.free(x);
    for (x, 0..) |*s, i| s.* = if ((i / rate) % 7 == 6) 0 else 0.3;
    const cs = try Model.chunks(gpa, x, 35 * rate);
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
