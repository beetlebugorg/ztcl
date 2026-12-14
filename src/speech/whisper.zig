//! The family Whisper (`model_type` `whisper`): the encoder-decoder of
//! OpenAI Whisper in the safetensors layout of `transformers`
//! (`modeling_whisper.py` and `feature_extraction_whisper.py`, Apache
//! 2.0).
//!
//! - Features: the samples go to 30 s (zeros at the end). An STFT of 400
//!   points with a periodic Hann window, a hop of 160, and reflect
//!   padding of 200 at each end; the last frame is dropped, so 3,000
//!   frames. The power goes through the Slaney mel bank, then
//!   log10(max(x, 1e-10)), a floor of the largest value - 8, and
//!   (x + 4) / 4.
//! - Length: a pass encodes 3,000 frames (30 s). With `Options.audio_ctx`
//!   it encodes only the frames of the audio, rounded up to a multiple of
//!   64 frames, with 2 s of silence after the audio (`framesFor`), as the
//!   `audio_ctx` of other runtimes. That changes the text of a short clip,
//!   so only the partial texts of a stream use it. The frames after the
//!   audio are silence, so the features of the frames that stay change
//!   only at the edge of the audio. The encoder and the cross-attention
//!   use the first positions only, so 5 s of speech costs about 1/6 of
//!   30 s.
//! - Encoder: Conv1d (kernel 3, padding 1) and GELU, Conv1d (kernel 3,
//!   stride 2) and GELU, the learned positions, then pre-LayerNorm blocks
//!   of self-attention and an MLP with GELU, and a last LayerNorm.
//! - Decoder: token embeddings and learned positions, pre-LayerNorm
//!   blocks of causal self-attention, cross-attention, and an MLP, and a
//!   last LayerNorm. The logits use the token embedding (tied weights).
//! - Prompt: `<|startoftranscript|> <|LANG|> <|transcribe|>
//!   <|notimestamps|>`. With no language, the language token is the one
//!   with the largest logit after `<|startoftranscript|>`. The greedy
//!   search picks only text tokens and `<|endoftext|>`.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const st = @import("safetensors.zig");
const k = @import("kernels.zig");
const feat = @import("features.zig");
const Mat = k.Mat;

pub const Error = error{ BadWeights, BadConfig } || std.mem.Allocator.Error;

pub const chunk_samples = 30 * 16000;
pub const frames = 3000;

/// The count of frames that a pass encodes for `samples` samples: the
/// frames of the audio and 2 s of silence after them, rounded up to a
/// multiple of 64, at most 3,000. With no silence after the audio, the
/// decoder of whisper-base repeats the text of a short clip.
pub fn framesFor(samples: usize) usize {
    const need = samples / 160 + 1 + 200;
    return @min(frames, (need + 63) / 64 * 64);
}

pub const Config = struct {
    d: usize,
    enc_layers: usize,
    dec_layers: usize,
    enc_heads: usize,
    dec_heads: usize,
    enc_ffn: usize,
    dec_ffn: usize,
    mels: usize,
    vocab: usize,
    src_pos: usize,
    tgt_pos: usize,
    eos: u32,
};

const J = std.json.Value;

fn int(o: J, name: []const u8, lo: i64, hi: i64) Error!usize {
    const v = o.object.get(name) orelse return error.BadConfig;
    if (v != .integer or v.integer < lo or v.integer > hi) return error.BadConfig;
    return @intCast(v.integer);
}

pub fn configOf(root: J) Error!Config {
    const c: Config = .{
        .d = try int(root, "d_model", 16, 8192),
        .enc_layers = try int(root, "encoder_layers", 1, 256),
        .dec_layers = try int(root, "decoder_layers", 1, 256),
        .enc_heads = try int(root, "encoder_attention_heads", 1, 256),
        .dec_heads = try int(root, "decoder_attention_heads", 1, 256),
        .enc_ffn = try int(root, "encoder_ffn_dim", 16, 65536),
        .dec_ffn = try int(root, "decoder_ffn_dim", 16, 65536),
        .mels = try int(root, "num_mel_bins", 8, 512),
        .vocab = try int(root, "vocab_size", 16, 1 << 20),
        .src_pos = try int(root, "max_source_positions", 1, 1 << 16),
        .tgt_pos = try int(root, "max_target_positions", 8, 1 << 16),
        .eos = @intCast(try int(root, "eos_token_id", 0, (1 << 20) - 1)),
    };
    if (c.d % c.enc_heads != 0 or c.d % c.dec_heads != 0) return error.BadConfig;
    // The encoder of 3,000 frames gives 1,500 positions.
    if (c.src_pos != frames / 2 or c.eos >= c.vocab) return error.BadConfig;
    return c;
}

const Norm = struct { g: []f32, b: []f32 };

const Attn = struct {
    q: Mat,
    q_b: []f32,
    kk: Mat,
    v: Mat,
    v_b: []f32,
    o: Mat,
    o_b: []f32,
};

const EncLayer = struct {
    ln1: Norm,
    att: Attn,
    ln2: Norm,
    fc1: Mat,
    fc1_b: []f32,
    fc2: Mat,
    fc2_b: []f32,
};

const DecLayer = struct {
    ln1: Norm,
    self: Attn,
    ln2: Norm,
    cross: Attn,
    ln3: Norm,
    fc1: Mat,
    fc1_b: []f32,
    fc2: Mat,
    fc2_b: []f32,
};

pub const Model = struct {
    cfg: Config,
    arena: std.heap.ArenaAllocator,
    conv1: []f32,
    conv1_b: []f32,
    conv2: []f32,
    conv2_b: []f32,
    enc_pos: Mat,
    enc: []EncLayer,
    enc_ln: Norm,
    embed: Mat,
    dec_pos: Mat,
    dec: []DecLayer,
    dec_ln: Norm,
    /// The mel bank, the window, and the DFT tables of the features.
    bank: []f32,
    window: []f64,
    cos: []f32,
    sin: []f32,

    pub fn deinit(m: *Model) void {
        m.arena.deinit();
    }

    pub fn encoderWork(m: *const Model, fr: usize) usize {
        const c = m.cfg;
        const s = fr / 2;
        return fr * 201 * 400 + fr * c.d * c.mels * 3 + s * c.d * c.d * 3 +
            s * c.enc_layers * (4 * c.d * c.d + 2 * c.d * c.enc_ffn + 2 * s * c.d);
    }

    pub fn stepWork(m: *const Model, fr: usize, pos: usize) usize {
        const c = m.cfg;
        return c.dec_layers * (8 * c.d * c.d + 2 * c.d * c.dec_ffn + 2 * (fr / 2 + pos) * c.d) + c.vocab * c.d;
    }
};

const Loader = struct {
    f: *const st.File,
    a: std.mem.Allocator,
    name: std.ArrayList(u8) = .empty,

    fn get(l: *Loader, comptime fmt: []const u8, args: anytype) Error!*const st.Tensor {
        l.name.clearRetainingCapacity();
        try l.name.print(l.a, fmt, args);
        return l.f.get(l.name.items) orelse error.BadWeights;
    }

    fn mat(l: *Loader, rows: usize, cols: usize, comptime fmt: []const u8, args: anytype) Error!Mat {
        const t = try l.get(fmt, args);
        const dt: k.WType = switch (t.dtype) {
            .bf16 => .bf16,
            .f32 => .f32,
            else => return error.BadWeights,
        };
        if (t.rank < 2 or t.shape[0] != rows or t.count() != @as(u64, rows) * cols) return error.BadWeights;
        return .{ .dtype = dt, .data = t.data, .rows = rows, .cols = cols };
    }

    fn vec(l: *Loader, n: usize, comptime fmt: []const u8, args: anytype) Error![]f32 {
        const t = try l.get(fmt, args);
        if (t.count() != n) return error.BadWeights;
        const out = try l.a.alloc(f32, n);
        switch (t.dtype) {
            .bf16 => {
                const p: [*]align(1) const u16 = @ptrCast(t.data.ptr);
                for (out, 0..) |*o, i| o.* = k.bf16(p[i]);
            },
            .f32 => {
                const p: [*]align(1) const f32 = @ptrCast(t.data.ptr);
                for (out, 0..) |*o, i| o.* = p[i];
            },
            else => return error.BadWeights,
        }
        return out;
    }

    fn norm(l: *Loader, n: usize, comptime pre: []const u8, args: anytype) Error!Norm {
        return .{ .g = try l.vec(n, pre ++ ".weight", args), .b = try l.vec(n, pre ++ ".bias", args) };
    }

    fn attn(l: *Loader, d: usize, comptime pre: []const u8, args: anytype) Error!Attn {
        return .{
            .q = try l.mat(d, d, pre ++ ".q_proj.weight", args),
            .q_b = try l.vec(d, pre ++ ".q_proj.bias", args),
            .kk = try l.mat(d, d, pre ++ ".k_proj.weight", args),
            .v = try l.mat(d, d, pre ++ ".v_proj.weight", args),
            .v_b = try l.vec(d, pre ++ ".v_proj.bias", args),
            .o = try l.mat(d, d, pre ++ ".out_proj.weight", args),
            .o_b = try l.vec(d, pre ++ ".out_proj.bias", args),
        };
    }
};

/// The weights of a conv of `cout` x `cin` x 3, as [tap][cout][cin].
fn conv(l: *Loader, cout: usize, cin: usize, comptime name: []const u8) Error![]f32 {
    const w = try l.vec(cout * cin * 3, name, .{});
    const out = try l.a.alloc(f32, w.len);
    for (0..cout) |o| for (0..cin) |i| for (0..3) |j| {
        out[(j * cout + o) * cin + i] = w[(o * cin + i) * 3 + j];
    };
    return out;
}

pub fn load(gpa: std.mem.Allocator, cfg: Config, f: *const st.File) Error!Model {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    var l: Loader = .{ .f = f, .a = arena.allocator() };
    const a = l.a;
    const d = cfg.d;
    var m: Model = undefined;
    m.cfg = cfg;
    m.conv1 = try conv(&l, d, cfg.mels, "model.encoder.conv1.weight");
    m.conv1_b = try l.vec(d, "model.encoder.conv1.bias", .{});
    m.conv2 = try conv(&l, d, d, "model.encoder.conv2.weight");
    m.conv2_b = try l.vec(d, "model.encoder.conv2.bias", .{});
    m.enc_pos = try l.mat(cfg.src_pos, d, "model.encoder.embed_positions.weight", .{});
    m.enc = try a.alloc(EncLayer, cfg.enc_layers);
    for (m.enc, 0..) |*x, i| {
        const p = "model.encoder.layers.{d}";
        x.ln1 = try l.norm(d, p ++ ".self_attn_layer_norm", .{i});
        x.att = try l.attn(d, p ++ ".self_attn", .{i});
        x.ln2 = try l.norm(d, p ++ ".final_layer_norm", .{i});
        x.fc1 = try l.mat(cfg.enc_ffn, d, p ++ ".fc1.weight", .{i});
        x.fc1_b = try l.vec(cfg.enc_ffn, p ++ ".fc1.bias", .{i});
        x.fc2 = try l.mat(d, cfg.enc_ffn, p ++ ".fc2.weight", .{i});
        x.fc2_b = try l.vec(d, p ++ ".fc2.bias", .{i});
    }
    m.enc_ln = try l.norm(d, "model.encoder.layer_norm", .{});
    m.embed = try l.mat(cfg.vocab, d, "model.decoder.embed_tokens.weight", .{});
    m.dec_pos = try l.mat(cfg.tgt_pos, d, "model.decoder.embed_positions.weight", .{});
    m.dec = try a.alloc(DecLayer, cfg.dec_layers);
    for (m.dec, 0..) |*x, i| {
        const p = "model.decoder.layers.{d}";
        x.ln1 = try l.norm(d, p ++ ".self_attn_layer_norm", .{i});
        x.self = try l.attn(d, p ++ ".self_attn", .{i});
        x.ln2 = try l.norm(d, p ++ ".encoder_attn_layer_norm", .{i});
        x.cross = try l.attn(d, p ++ ".encoder_attn", .{i});
        x.ln3 = try l.norm(d, p ++ ".final_layer_norm", .{i});
        x.fc1 = try l.mat(cfg.dec_ffn, d, p ++ ".fc1.weight", .{i});
        x.fc1_b = try l.vec(cfg.dec_ffn, p ++ ".fc1.bias", .{i});
        x.fc2 = try l.mat(d, cfg.dec_ffn, p ++ ".fc2.weight", .{i});
        x.fc2_b = try l.vec(d, p ++ ".fc2.bias", .{i});
    }
    m.dec_ln = try l.norm(d, "model.decoder.layer_norm", .{});
    // The features: n_fft 400, 201 bins.
    m.bank = try a.alloc(f32, cfg.mels * 201);
    feat.slaneyBank(m.bank, @intCast(cfg.mels), 201, 16000);
    m.window = try a.alloc(f64, 400);
    for (m.window, 0..) |*w, i| w.* = 0.5 - 0.5 * @cos(2 * std.math.pi * @as(f64, @floatFromInt(i)) / 400);
    m.cos = try a.alloc(f32, 201 * 400);
    m.sin = try a.alloc(f32, 201 * 400);
    for (0..201) |b| for (0..400) |i| {
        const x = 2 * std.math.pi * @as(f64, @floatFromInt((b * i) % 400)) / 400;
        m.cos[b * 400 + i] = @floatCast(@cos(x));
        m.sin[b * 400 + i] = @floatCast(@sin(x));
    };
    m.arena = arena;
    return m;
}

/// The features of at most 30 s of samples: the first `fr` of the 3,000
/// frames x mels (`framesFor`).
pub fn features(m: *const Model, gpa: std.mem.Allocator, x: []const f32, fr: usize) ![]f32 {
    std.debug.assert(fr <= frames and fr % 2 == 0);
    const M = m.cfg.mels;
    const n = chunk_samples;
    const out = try gpa.alloc(f32, fr * M);
    errdefer gpa.free(out);
    var frame: [400]f32 = undefined;
    var pow: [201]f64 = undefined;
    var top: f32 = -std.math.inf(f32);
    for (0..fr) |t| {
        for (&frame, 0..) |*s, i| {
            // Reflect padding of 200 at each end of the padded 30 s.
            var p = @as(isize, @intCast(t * 160 + i)) - 200;
            if (p < 0) p = -p;
            if (p >= n) p = 2 * (n - 1) - p;
            const u: usize = @intCast(p);
            const v: f32 = if (u < x.len) x[u] else 0;
            s.* = @floatCast(@as(f64, v) * m.window[i]);
        }
        for (&pow, 0..) |*w, b| {
            const re = k.dot(&frame, m.cos[b * 400 ..][0..400]);
            const im = k.dot(&frame, m.sin[b * 400 ..][0..400]);
            w.* = @as(f64, re) * re + @as(f64, im) * im;
        }
        for (0..M) |j| {
            var acc: f64 = 0;
            for (m.bank[j * 201 ..][0..201], pow) |w, q| acc += w * q;
            const v: f32 = @floatCast(std.math.log10(@max(acc, 1e-10)));
            out[t * M + j] = v;
            top = @max(top, v);
        }
    }
    for (out) |*v| v.* = (@max(v.*, top - 8) + 4) / 4;
    return out;
}

/// The error function: formula 7.1.26 of Abramowitz and Stegun, with an
/// absolute error under 1.5e-7.
fn erf(x: f32) f32 {
    const z: f64 = @abs(x);
    const t = 1 / (1 + 0.3275911 * z);
    const poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
    const e: f32 = @floatCast(1 - poly * @exp(-z * z));
    return if (x >= 0) e else -e;
}

fn gelu(x: f32) f32 {
    return 0.5 * x * (1 + erf(x * std.math.sqrt1_2));
}

fn layernorm(out: []f32, x: []const f32, width: usize, n: Norm) void {
    var r: usize = 0;
    while (r * width < x.len) : (r += 1) {
        const a = x[r * width ..][0..width];
        const o = out[r * width ..][0..width];
        var mean: f32 = 0;
        for (a) |v| mean += v;
        mean /= @floatFromInt(width);
        var vr: f32 = 0;
        for (a) |v| vr += (v - mean) * (v - mean);
        const f = 1 / @sqrt(vr / @as(f32, @floatFromInt(width)) + 1e-5);
        for (o, a, n.g, n.b) |*y, v, g, b| y.* = (v - mean) * f * g + b;
    }
}

/// The encoder output: fr / 2 x d, for the `fr` frames of `fe`.
pub fn encode(m: *const Model, gpa: std.mem.Allocator, ctx: k.Ctx, fe: []const f32) ![]f32 {
    const c = m.cfg;
    const d = c.d;
    const M = c.mels;
    const nf = fe.len / M;
    const S = nf / 2;
    // Conv1: nf x M to nf x d, as 3 linears over shifted rows.
    const h1 = try gpa.alloc(f32, nf * d);
    defer gpa.free(h1);
    const tmp = try gpa.alloc(f32, nf * @max(d, c.enc_ffn));
    defer gpa.free(tmp);
    for (0..nf) |t| @memcpy(h1[t * d ..][0..d], m.conv1_b);
    for (0..3) |j| {
        const w: Mat = .{ .dtype = .f32, .data = std.mem.sliceAsBytes(m.conv1[j * d * M ..][0 .. d * M]), .rows = d, .cols = M };
        k.linear(ctx, tmp, fe, nf, w, null);
        // Output row t takes input row t + j - 1.
        for (0..nf) |t| {
            const s = @as(isize, @intCast(t + j)) - 1;
            if (s < 0 or s >= nf) continue;
            const row = tmp[@as(usize, @intCast(s)) * d ..][0..d];
            for (h1[t * d ..][0..d], row) |*y, v| y.* += v;
        }
    }
    for (h1) |*v| v.* = gelu(v.*);
    // Conv2: stride 2.
    const x = try gpa.alloc(f32, S * d);
    defer gpa.free(x);
    for (0..S) |t| @memcpy(x[t * d ..][0..d], m.conv2_b);
    for (0..3) |j| {
        const w: Mat = .{ .dtype = .f32, .data = std.mem.sliceAsBytes(m.conv2[j * d * d ..][0 .. d * d]), .rows = d, .cols = d };
        k.linear(ctx, tmp, h1, nf, w, null);
        for (0..S) |t| {
            const s = @as(isize, @intCast(2 * t + j)) - 1;
            if (s < 0 or s >= nf) continue;
            const row = tmp[@as(usize, @intCast(s)) * d ..][0..d];
            for (x[t * d ..][0..d], row) |*y, v| y.* += v;
        }
    }
    const prow = try gpa.alloc(f32, d);
    defer gpa.free(prow);
    for (0..S) |t| {
        m.enc_pos.row(t, prow);
        for (x[t * d ..][0..d], prow) |*y, p| y.* = gelu(y.*) + p;
    }
    // Blocks.
    const n = try gpa.alloc(f32, S * d);
    defer gpa.free(n);
    const q = try gpa.alloc(f32, S * d);
    defer gpa.free(q);
    const kk = try gpa.alloc(f32, S * d);
    defer gpa.free(kk);
    const v = try gpa.alloc(f32, S * d);
    defer gpa.free(v);
    const att = try gpa.alloc(f32, S * d);
    defer gpa.free(att);
    const scratch = try gpa.alloc(f32, c.enc_heads * 8 * S);
    defer gpa.free(scratch);
    const hd = d / c.enc_heads;
    for (m.enc) |*L| {
        layernorm(n, x, d, L.ln1);
        k.linear(ctx, q, n, S, L.att.q, L.att.q_b);
        k.linear(ctx, kk, n, S, L.att.kk, null);
        k.linear(ctx, v, n, S, L.att.v, L.att.v_b);
        const at: k.Attn = .{ .q = q, .k = kk, .v = v, .out = att, .tq = S, .tk = S, .heads = c.enc_heads, .kv_heads = c.enc_heads, .dim = hd, .scratch = scratch };
        at.run(ctx);
        k.linear(ctx, n, att, S, L.att.o, L.att.o_b);
        for (x, n) |*a, b| a.* += b;
        layernorm(n, x, d, L.ln2);
        k.linear(ctx, tmp, n, S, L.fc1, L.fc1_b);
        for (tmp[0 .. S * c.enc_ffn]) |*a| a.* = gelu(a.*);
        k.linear(ctx, n, tmp, S, L.fc2, L.fc2_b);
        for (x, n) |*a, b| a.* += b;
    }
    const out = try gpa.alloc(f32, S * d);
    layernorm(out, x, d, m.enc_ln);
    return out;
}

pub const Decoder = struct {
    m: *const Model,
    gpa: std.mem.Allocator,
    ctx: k.Ctx,
    max: usize,
    pos: usize = 0,
    /// The count of encoder positions.
    src: usize,
    ck: [][]f32,
    cv: [][]f32,
    sk: [][]f32,
    sv: [][]f32,
    x: []f32,
    n: []f32,
    q: []f32,
    o: []f32,
    t1: []f32,
    h: []f32,
    scratch: []f32,
    logits: []f32,

    pub fn init(m: *const Model, gpa: std.mem.Allocator, ctx: k.Ctx, mem: []const f32, max: usize) !Decoder {
        const c = m.cfg;
        const d = c.d;
        const S = mem.len / d;
        var s: Decoder = undefined;
        s.src = S;
        s.m = m;
        s.gpa = gpa;
        s.ctx = ctx;
        s.max = @min(max, c.tgt_pos);
        s.pos = 0;
        s.ck = try gpa.alloc([]f32, c.dec_layers);
        s.cv = try gpa.alloc([]f32, c.dec_layers);
        s.sk = try gpa.alloc([]f32, c.dec_layers);
        s.sv = try gpa.alloc([]f32, c.dec_layers);
        for (m.dec, 0..) |*L, i| {
            s.ck[i] = try gpa.alloc(f32, S * d);
            s.cv[i] = try gpa.alloc(f32, S * d);
            k.linear(ctx, s.ck[i], mem, S, L.cross.kk, null);
            k.linear(ctx, s.cv[i], mem, S, L.cross.v, L.cross.v_b);
            s.sk[i] = try gpa.alloc(f32, s.max * d);
            s.sv[i] = try gpa.alloc(f32, s.max * d);
        }
        s.x = try gpa.alloc(f32, d);
        s.n = try gpa.alloc(f32, d);
        s.q = try gpa.alloc(f32, d);
        s.o = try gpa.alloc(f32, d);
        s.t1 = try gpa.alloc(f32, d);
        s.h = try gpa.alloc(f32, c.dec_ffn);
        s.scratch = try gpa.alloc(f32, c.dec_heads * @max(S, s.max));
        s.logits = try gpa.alloc(f32, c.vocab);
        return s;
    }

    pub fn deinit(s: *Decoder) void {
        const a = s.gpa;
        for (s.ck, s.cv, s.sk, s.sv) |x1, x2, x3, x4| {
            a.free(x1);
            a.free(x2);
            a.free(x3);
            a.free(x4);
        }
        a.free(s.ck);
        a.free(s.cv);
        a.free(s.sk);
        a.free(s.sv);
        for ([_][]f32{ s.x, s.n, s.q, s.o, s.t1, s.h, s.scratch, s.logits }) |b| a.free(b);
    }

    /// Feeds one token. With `want`, fills `logits`.
    pub fn step(s: *Decoder, token: u32, want: bool) void {
        const m = s.m;
        const c = m.cfg;
        const d = c.d;
        const p = s.pos;
        std.debug.assert(p < s.max and token < c.vocab);
        m.embed.row(token, s.x);
        m.dec_pos.row(p, s.t1);
        for (s.x, s.t1) |*a, b| a.* += b;
        const hd = d / c.dec_heads;
        for (m.dec, 0..) |*L, i| {
            layernorm(s.n, s.x, d, L.ln1);
            k.linear(s.ctx, s.q, s.n, 1, L.self.q, L.self.q_b);
            k.linear(s.ctx, s.sk[i][p * d ..][0..d], s.n, 1, L.self.kk, null);
            k.linear(s.ctx, s.sv[i][p * d ..][0..d], s.n, 1, L.self.v, L.self.v_b);
            const a1: k.Attn = .{ .q = s.q, .k = s.sk[i], .v = s.sv[i], .out = s.o, .tq = 1, .tk = p + 1, .heads = c.dec_heads, .kv_heads = c.dec_heads, .dim = hd, .scratch = s.scratch };
            a1.run(s.ctx);
            k.linear(s.ctx, s.t1, s.o, 1, L.self.o, L.self.o_b);
            for (s.x, s.t1) |*a, b| a.* += b;
            layernorm(s.n, s.x, d, L.ln2);
            k.linear(s.ctx, s.q, s.n, 1, L.cross.q, L.cross.q_b);
            const a2: k.Attn = .{ .q = s.q, .k = s.ck[i], .v = s.cv[i], .out = s.o, .tq = 1, .tk = s.src, .heads = c.dec_heads, .kv_heads = c.dec_heads, .dim = hd, .scratch = s.scratch };
            a2.run(s.ctx);
            k.linear(s.ctx, s.t1, s.o, 1, L.cross.o, L.cross.o_b);
            for (s.x, s.t1) |*a, b| a.* += b;
            layernorm(s.n, s.x, d, L.ln3);
            k.linear(s.ctx, s.h, s.n, 1, L.fc1, L.fc1_b);
            for (s.h) |*a| a.* = gelu(a.*);
            k.linear(s.ctx, s.t1, s.h, 1, L.fc2, L.fc2_b);
            for (s.x, s.t1) |*a, b| a.* += b;
        }
        s.pos += 1;
        if (!want) return;
        layernorm(s.n, s.x, d, m.dec_ln);
        k.linear(s.ctx, s.logits, s.n, 1, m.embed, null);
    }

    /// The id in lo..hi with the largest logit, and also `extra`.
    pub fn best(s: *const Decoder, lo: u32, hi: u32, extra: ?u32) u32 {
        var b: u32 = lo;
        for (lo..hi) |j| {
            if (s.logits[j] > s.logits[b]) b = @intCast(j);
        }
        if (extra) |e| if (s.logits[e] > s.logits[b]) return e;
        return b;
    }
};

test "whisper: the frames of a pass" {
    try std.testing.expectEqual(@as(usize, 256), framesFor(1600));
    try std.testing.expectEqual(@as(usize, 704), framesFor(5 * 16000));
    try std.testing.expectEqual(@as(usize, 3000), framesFor(chunk_samples));
    try std.testing.expectEqual(@as(usize, 3000), framesFor(29 * 16000 + 15000));
}

test "whisper: erf and gelu" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.8427008), erf(1), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.8427008), erf(-1), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8413447), gelu(1), 1e-6);
    try std.testing.expectEqual(@as(f32, 0), gelu(0));
}
