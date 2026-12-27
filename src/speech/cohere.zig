//! The family Cohere Transcribe 2 (`model_type` `cohere_asr_v2`): a
//! FastConformer encoder and a Transformer decoder with cross-attention.
//!
//! The math follows `modeling_cohere_asr_v2.py` of `transformers`
//! (Apache 2.0); docs/dev/transcribe.md has the layout. The names of
//! the tensors are the names of the file (the training code), and
//! `conversion_mapping.py` of `transformers` maps them to its names.
//!
//! - Subsampling: Conv2d 1 to C (3x3, stride 2, padding 1), SiLU, then
//!   two times a depthwise Conv2d (3x3, stride 2) and a pointwise Conv2d
//!   with SiLU. The activations are channel-last ([time][freq][C]), so a
//!   pointwise Conv2d is one `linear`. The C x F values of a frame (in
//!   the order c * F + f) go through a linear layer to the width of the
//!   encoder.
//! - The reference masks the frames past the valid length after each
//!   conv. This code runs on the valid frames only, so the zero padding
//!   of each conv is the same as the masked frames, and the attention
//!   and the conv module see no padding.
//! - Encoder block: x += 0.5 FF(norm x); x += Attn(norm x); x +=
//!   Conv(norm x); x += 0.5 FF(norm x). Attention has RMSNorm on each
//!   head of q and k, then RoPE. The conv module has a pointwise conv to
//!   2 C, GLU, a depthwise conv, BatchNorm (folded into a scale and a
//!   shift at load), SiLU, and a pointwise conv.
//! - Decoder: a token embedding with no scale, layers of self-attention
//!   (GQA, RoPE, RMSNorm of q and k), cross-attention (RMSNorm of q and
//!   k, no RoPE), and a SwiGLU MLP, each after an RMSNorm. The logits
//!   use the token embedding (tied weights). The search is greedy.
//!
//! Each shape comes from `config.json` and has a bound. `load` checks
//! the shape and the dtype of each tensor against the config before a
//! kernel reads it.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const st = @import("safetensors.zig");
const k = @import("kernels.zig");
const Mat = k.Mat;

pub const Error = error{ BadWeights, BadConfig } || std.mem.Allocator.Error;

pub const Enc = struct {
    hidden: usize,
    layers: usize,
    heads: usize,
    inter: usize,
    conv_kernel: usize,
    channels: usize,
    mels: usize,
    sub_layers: usize,
    eps: f32,
    theta: f64,
    ff_scale: f32,
};

pub const Dec = struct {
    vocab: usize,
    hidden: usize,
    layers: usize,
    heads: usize,
    kv_heads: usize,
    head_dim: usize,
    inter: usize,
    eps: f32,
    theta: f64,
    max_pos: usize,
};

pub const Config = struct {
    enc: Enc,
    dec: Dec,
    eos: u32,
    /// The encoder block of the CTC head of the word times, and the size
    /// of its vocabulary; null with no `alignment_head_config`.
    ctc_layer: ?usize = null,
    ctc_vocab: usize = 0,
};

const J = std.json.Value;

fn field(o: J, name: []const u8) Error!J {
    if (o != .object) return error.BadConfig;
    return o.object.get(name) orelse error.BadConfig;
}

fn int(o: J, name: []const u8, lo: i64, hi: i64) Error!usize {
    const v = try field(o, name);
    if (v != .integer or v.integer < lo or v.integer > hi) return error.BadConfig;
    return @intCast(v.integer);
}

fn float(o: J, name: []const u8, lo: f64, hi: f64) Error!f64 {
    const v = try field(o, name);
    const x: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => return error.BadConfig,
    };
    if (!(x >= lo and x <= hi)) return error.BadConfig;
    return x;
}

fn floatOr(o: J, name: []const u8, lo: f64, hi: f64, d: f64) Error!f64 {
    if (o.object.get(name) == null) return d;
    return float(o, name, lo, hi);
}

/// Reads the sizes of the model from the root object of `config.json`.
pub fn configOf(root: J) Error!Config {
    const e = try field(root, "encoder_config");
    const d = try field(root, "decoder_config");
    const sub = try int(e, "subsampling_factor", 2, 64);
    if (!std.math.isPowerOfTwo(sub)) return error.BadConfig;
    const c: Config = .{
        .enc = .{
            .hidden = try int(e, "hidden_size", 16, 8192),
            .layers = try int(e, "num_hidden_layers", 1, 256),
            .heads = try int(e, "num_attention_heads", 1, 256),
            .inter = try int(e, "intermediate_size", 16, 65536),
            .conv_kernel = try int(e, "conv_kernel_size", 1, 63),
            .channels = try int(e, "subsampling_conv_channels", 1, 4096),
            .mels = try int(e, "num_mel_bins", 8, 512),
            .sub_layers = std.math.log2_int(usize, sub),
            .eps = @floatCast(try float(e, "rms_norm_eps", 0, 1)),
            .theta = try float(try field(e, "rope_parameters"), "rope_theta", 1, 1e9),
            .ff_scale = @floatCast(try floatOr(e, "feed_forward_residual_scale", 0, 1, 0.5)),
        },
        .dec = .{
            .vocab = try int(d, "vocab_size", 16, 1 << 20),
            .hidden = try int(d, "hidden_size", 16, 16384),
            .layers = try int(d, "num_hidden_layers", 1, 256),
            .heads = try int(d, "num_attention_heads", 1, 256),
            .kv_heads = try int(d, "num_key_value_heads", 1, 256),
            .head_dim = try int(d, "head_dim", 2, 1024),
            .inter = try int(d, "intermediate_size", 16, 65536),
            .eps = @floatCast(try float(d, "rms_norm_eps", 0, 1)),
            .theta = try float(try field(d, "rope_parameters"), "rope_theta", 1, 1e9),
            .max_pos = try int(d, "max_position_embeddings", 16, 1 << 16),
        },
        .eos = @intCast(try int(d, "eos_token_id", 0, (1 << 20) - 1)),
    };
    if (c.enc.hidden % c.enc.heads != 0 or (c.enc.hidden / c.enc.heads) % 2 != 0) return error.BadConfig;
    if (c.dec.heads % c.dec.kv_heads != 0 or c.dec.head_dim % 2 != 0) return error.BadConfig;
    if (c.enc.conv_kernel % 2 != 1) return error.BadConfig;
    if ((c.enc.mels >> @intCast(c.enc.sub_layers)) == 0) return error.BadConfig;
    if (c.eos >= c.dec.vocab) return error.BadConfig;
    var out = c;
    if (root.object.get("alignment_head_config")) |h| {
        if (h != .object) return error.BadConfig;
        const layer = try int(h, "word_timestamp_layer", 0, 255);
        // `hidden_states[layer + 1]` of the reference: the output of
        // block `layer`.
        if (layer >= c.enc.layers) return error.BadConfig;
        out.ctc_layer = layer;
        out.ctc_vocab = try int(h, "vocab_size", 2, 1 << 20);
    }
    return out;
}

const EncLayer = struct {
    ff: [2]FF,
    norm_ff: [2][]f32,
    norm_att: []f32,
    norm_conv: []f32,
    q: Mat,
    kk: Mat,
    v: Mat,
    o: Mat,
    o_b: []f32,
    q_norm: []f32,
    k_norm: []f32,
    pw1: Mat,
    pw1_b: []f32,
    dw: []f32,
    /// The depthwise bias and BatchNorm, folded: y = conv * scale + shift.
    scale: []f32,
    shift: []f32,
    pw2: Mat,
    pw2_b: []f32,
};

const FF = struct {
    gate: Mat,
    up: Mat,
    down: Mat,
    gate_b: ?[]f32,
    up_b: ?[]f32,
    down_b: ?[]f32,
};

const DecLayer = struct {
    self_norm: []f32,
    sq: Mat,
    sk: Mat,
    sv: Mat,
    so: Mat,
    sq_norm: []f32,
    sk_norm: []f32,
    cross_norm: []f32,
    cq: Mat,
    ck: Mat,
    cv: Mat,
    co: Mat,
    cq_norm: []f32,
    ck_norm: []f32,
    ffn_norm: []f32,
    ff: FF,
};

pub const Model = struct {
    cfg: Config,
    arena: std.heap.ArenaAllocator,
    sub_w0: []f32,
    sub_b0: []f32,
    sub_dw: [][]f32,
    sub_dw_b: [][]f32,
    sub_pw: []Mat,
    sub_pw_b: [][]f32,
    sub_out: Mat,
    sub_out_b: []f32,
    enc: []EncLayer,
    enc_norm: []f32,
    bridge: Mat,
    embed: Mat,
    dec: []DecLayer,
    dec_norm: []f32,
    /// The CTC head of the word times (a conv of kernel 1), if the file
    /// has it.
    ctc: ?Mat = null,
    ctc_b: []f32 = &.{},

    pub fn deinit(m: *Model) void {
        m.arena.deinit();
    }

    /// Multiply-adds of the encoder for `frames` feature frames, and of
    /// one decoder step over `src` encoder frames.
    pub fn encoderWork(m: *const Model, frames: usize) usize {
        const e = m.cfg.enc;
        const s = frames >> @intCast(e.sub_layers);
        const per = 6 * e.hidden * e.inter + 4 * e.hidden * e.hidden + 3 * e.hidden * e.hidden + s * e.hidden;
        return frames * 64 * e.channels * e.channels / 4 + s *| (e.layers * per + e.channels * (e.mels >> @intCast(e.sub_layers)) * e.hidden);
    }

    pub fn stepWork(m: *const Model, src: usize, pos: usize) usize {
        const d = m.cfg.dec;
        const per = 2 * d.hidden * d.hidden + 2 * d.hidden * d.kv_heads * d.head_dim + 2 * d.hidden * d.hidden + 3 * d.hidden * d.inter + (src + pos) * d.heads * d.head_dim * 2;
        return d.layers * per + d.vocab * d.hidden;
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

    /// A matrix of rows x cols (trailing dims of 1 are allowed: conv
    /// weights of a kernel of 1).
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

    /// A tensor of n values, as f32 in memory of the model.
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

    fn opt(l: *Loader, n: usize, comptime fmt: []const u8, args: anytype) Error!?[]f32 {
        return l.vec(n, fmt, args) catch |e| switch (e) {
            error.BadWeights => if (l.f.get(l.name.items) == null) null else e,
            else => e,
        };
    }

    fn ff(l: *Loader, h: usize, i: usize, comptime pre: []const u8, args: anytype) Error!FF {
        return .{
            .gate = try l.mat(i, h, pre ++ ".gate_proj.weight", args),
            .up = try l.mat(i, h, pre ++ ".up_proj.weight", args),
            .down = try l.mat(h, i, pre ++ ".down_proj.weight", args),
            .gate_b = try l.opt(i, pre ++ ".gate_proj.bias", args),
            .up_b = try l.opt(i, pre ++ ".up_proj.bias", args),
            .down_b = try l.opt(h, pre ++ ".down_proj.bias", args),
        };
    }
};

/// The weights of a conv of `ch` channels and `n` taps, from the order
/// [channel][tap] of the file to [tap][channel], so the loops over the
/// channels read memory in order.
fn taps(a: std.mem.Allocator, w: []const f32, ch: usize, n: usize) ![]f32 {
    const out = try a.alloc(f32, w.len);
    for (0..ch) |c| for (0..n) |j| {
        out[j * ch + c] = w[c * n + j];
    };
    return out;
}

/// Maps the tensors of `f` to a model of `cfg`. The model points into
/// the bytes of `f`.
pub fn load(gpa: std.mem.Allocator, cfg: Config, f: *const st.File) Error!Model {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    var l: Loader = .{ .f = f, .a = arena.allocator() };
    const a = l.a;
    const e = cfg.enc;
    const d = cfg.dec;
    const C = e.channels;
    const pre = "encoder.pre_encode";
    var m: Model = undefined;
    m.cfg = cfg;
    m.sub_w0 = try taps(a, try l.vec(C * 9, pre ++ ".conv.0.weight", .{}), C, 9);
    m.sub_b0 = try l.vec(C, pre ++ ".conv.0.bias", .{});
    const n = e.sub_layers - 1;
    m.sub_dw = try a.alloc([]f32, n);
    m.sub_dw_b = try a.alloc([]f32, n);
    m.sub_pw = try a.alloc(Mat, n);
    m.sub_pw_b = try a.alloc([]f32, n);
    for (0..n) |i| {
        // The layers of the list: conv, act, then (dw, pw, act) for each.
        const at = 2 + 3 * i;
        m.sub_dw[i] = try taps(a, try l.vec(C * 9, pre ++ ".conv.{d}.weight", .{at}), C, 9);
        m.sub_dw_b[i] = try l.vec(C, pre ++ ".conv.{d}.bias", .{at});
        m.sub_pw[i] = try l.mat(C, C, pre ++ ".conv.{d}.weight", .{at + 1});
        m.sub_pw_b[i] = try l.vec(C, pre ++ ".conv.{d}.bias", .{at + 1});
    }
    const fo = e.mels >> @intCast(e.sub_layers);
    m.sub_out = try l.mat(e.hidden, C * fo, pre ++ ".out.weight", .{});
    m.sub_out_b = try l.vec(e.hidden, pre ++ ".out.bias", .{});
    const H = e.hidden;
    const hd = H / e.heads;
    m.enc = try a.alloc(EncLayer, e.layers);
    for (m.enc, 0..) |*x, i| {
        const p = "encoder.layers.{d}";
        x.ff[0] = try l.ff(H, e.inter, p ++ ".feed_forward1", .{i});
        x.ff[1] = try l.ff(H, e.inter, p ++ ".feed_forward2", .{i});
        x.norm_ff[0] = try l.vec(H, p ++ ".norm_feed_forward1.weight", .{i});
        x.norm_ff[1] = try l.vec(H, p ++ ".norm_feed_forward2.weight", .{i});
        x.norm_att = try l.vec(H, p ++ ".norm_self_att.weight", .{i});
        x.norm_conv = try l.vec(H, p ++ ".norm_conv.weight", .{i});
        x.q = try l.mat(H, H, p ++ ".self_attn.linear_q.weight", .{i});
        x.kk = try l.mat(H, H, p ++ ".self_attn.linear_k.weight", .{i});
        x.v = try l.mat(H, H, p ++ ".self_attn.linear_v.weight", .{i});
        x.o = try l.mat(H, H, p ++ ".self_attn.linear_out.weight", .{i});
        x.o_b = try l.vec(H, p ++ ".self_attn.linear_out.bias", .{i});
        x.q_norm = try l.vec(hd, p ++ ".self_attn.q_norm.weight", .{i});
        x.k_norm = try l.vec(hd, p ++ ".self_attn.k_norm.weight", .{i});
        x.pw1 = try l.mat(2 * H, H, p ++ ".conv.pointwise_conv1.weight", .{i});
        x.pw1_b = try l.vec(2 * H, p ++ ".conv.pointwise_conv1.bias", .{i});
        x.dw = try taps(a, try l.vec(H * e.conv_kernel, p ++ ".conv.depthwise_conv.weight", .{i}), H, e.conv_kernel);
        const dwb = try l.vec(H, p ++ ".conv.depthwise_conv.bias", .{i});
        const bw = try l.vec(H, p ++ ".conv.batch_norm.weight", .{i});
        const bb = try l.vec(H, p ++ ".conv.batch_norm.bias", .{i});
        const mean = try l.vec(H, p ++ ".conv.batch_norm.running_mean", .{i});
        const vr = try l.vec(H, p ++ ".conv.batch_norm.running_var", .{i});
        x.scale = try a.alloc(f32, H);
        x.shift = try a.alloc(f32, H);
        for (0..H) |c| {
            const s = bw[c] / @sqrt(vr[c] + 1e-5);
            x.scale[c] = s;
            x.shift[c] = bb[c] + (dwb[c] - mean[c]) * s;
        }
        x.pw2 = try l.mat(H, H, p ++ ".conv.pointwise_conv2.weight", .{i});
        x.pw2_b = try l.vec(H, p ++ ".conv.pointwise_conv2.bias", .{i});
    }
    m.enc_norm = try l.vec(H, "encoder.final_norm.weight", .{});
    const D = d.hidden;
    const dp = "transf_decoder._decoder";
    m.bridge = try l.mat(D, H, dp ++ ".encoder_bridge.weight", .{});
    m.embed = try l.mat(d.vocab, D, dp ++ ".embedding.token_embedding.weight", .{});
    m.dec_norm = try l.vec(D, dp ++ ".final_norm.weight", .{});
    m.ctc = null;
    m.ctc_b = &.{};
    if (cfg.ctc_layer) |layer| {
        if (f.get(try std.fmt.allocPrint(a, "aux_ctc.heads.{d}.net.1.weight", .{layer})) != null) {
            m.ctc = try l.mat(cfg.ctc_vocab, H, "aux_ctc.heads.{d}.net.1.weight", .{layer});
            m.ctc_b = try l.vec(cfg.ctc_vocab, "aux_ctc.heads.{d}.net.1.bias", .{layer});
        }
    }
    const qd = d.heads * d.head_dim;
    const kvd = d.kv_heads * d.head_dim;
    m.dec = try a.alloc(DecLayer, d.layers);
    for (m.dec, 0..) |*x, i| {
        const p = dp ++ ".layers.{d}";
        x.self_norm = try l.vec(D, p ++ ".self_norm.weight", .{i});
        x.sq = try l.mat(qd, D, p ++ ".self_attention.q_proj.weight", .{i});
        x.sk = try l.mat(kvd, D, p ++ ".self_attention.k_proj.weight", .{i});
        x.sv = try l.mat(kvd, D, p ++ ".self_attention.v_proj.weight", .{i});
        x.so = try l.mat(D, qd, p ++ ".self_attention.o_proj.weight", .{i});
        x.sq_norm = try l.vec(d.head_dim, p ++ ".self_attention.q_norm.weight", .{i});
        x.sk_norm = try l.vec(d.head_dim, p ++ ".self_attention.k_norm.weight", .{i});
        x.cross_norm = try l.vec(D, p ++ ".cross_norm.weight", .{i});
        x.cq = try l.mat(qd, D, p ++ ".cross_attention.q_proj.weight", .{i});
        x.ck = try l.mat(qd, D, p ++ ".cross_attention.k_proj.weight", .{i});
        x.cv = try l.mat(qd, D, p ++ ".cross_attention.v_proj.weight", .{i});
        x.co = try l.mat(D, qd, p ++ ".cross_attention.o_proj.weight", .{i});
        x.cq_norm = try l.vec(d.head_dim, p ++ ".cross_attention.q_norm.weight", .{i});
        x.ck_norm = try l.vec(d.head_dim, p ++ ".cross_attention.k_norm.weight", .{i});
        x.ffn_norm = try l.vec(D, p ++ ".ffn_norm.weight", .{i});
        x.ff = try l.ff(D, d.inter, p ++ ".ffn", .{i});
    }
    m.arena = arena;
    return m;
}

/// RMSNorm of each head of each row, in place.
fn headNorm(x: []f32, rows: usize, stride: usize, heads: usize, dim: usize, g: []const f32, eps: f32) void {
    for (0..rows) |r| for (0..heads) |h| {
        const s = x[r * stride + h * dim ..][0..dim];
        k.rmsnorm(s, s, dim, g, eps);
    };
}

fn swiglu(ctx: k.Ctx, f: FF, out: []f32, x: []const f32, T: usize, g: []f32, u: []f32) void {
    k.linear(ctx, g, x, T, f.gate, f.gate_b);
    k.linear(ctx, u, x, T, f.up, f.up_b);
    const I = f.gate.rows;
    k.rows(ctx, T, .{ g, u, I }, struct {
        fn gates(c: struct { []f32, []f32, usize }, lo: usize, hi: usize) void {
            k.gate(.swiglu, c[0][lo * c[2] .. hi * c[2]], c[1][lo * c[2] ..]);
        }
    }.gates);
    k.linear(ctx, out, g, T, f.down, f.down_b);
}

/// A conv of 3 x 3 with stride 2 and padding 1 over [time][freq].
const Conv = struct {
    m: *const Model,
    in: []const f32,
    out: []f32,
    /// The size of the input.
    T: usize,
    F: usize,
    w: []const f32,
    b: []const f32,

    /// The place `i` of tap `d` around the output `o`, or null in the padding.
    fn at(o: usize, d: usize, n: usize) ?usize {
        const i = 2 * o + d;
        return if (i < 1 or i > n) null else i - 1;
    }

    /// From one channel to C, with the SiLU.
    fn first(c: Conv, lo: usize, hi: usize) void {
        const C = c.m.cfg.enc.channels;
        const F2 = (c.F - 1) / 2 + 1;
        for (lo..hi) |t| for (0..F2) |f| {
            const o = c.out[(t * F2 + f) * C ..][0..C];
            @memcpy(o, c.b);
            for (0..3) |dt| for (0..3) |df| {
                const it = at(t, dt, c.T) orelse continue;
                const jf = at(f, df, c.F) orelse continue;
                const v = c.in[it * c.F + jf];
                for (o, c.w[(dt * 3 + df) * C ..][0..C]) |*y, w| y.* += w * v;
            };
            k.gate(.silu, o, &.{});
        };
    }

    /// Each channel alone.
    fn depth(c: Conv, lo: usize, hi: usize) void {
        const C = c.m.cfg.enc.channels;
        const F2 = (c.F - 1) / 2 + 1;
        for (lo..hi) |t| for (0..F2) |f| {
            const o = c.out[(t * F2 + f) * C ..][0..C];
            @memcpy(o, c.b);
            for (0..3) |dt| for (0..3) |df| {
                const it = at(t, dt, c.T) orelse continue;
                const jf = at(f, df, c.F) orelse continue;
                k.tap(o, c.in[(it * c.F + jf) * C ..][0..C], c.w[(dt * 3 + df) * C ..][0..C]);
            };
        };
    }
};

/// The parts of an encoder block that are not a matmul, for the rows lo..hi.
const Block = struct {
    m: *const Model,
    L: *const EncLayer,
    rope: *const k.Rope,
    S: usize,
    x: []f32,
    n: []f32,
    y: []f32,
    q: []f32,
    kk: []f32,
    g: []f32,
    u: []f32,

    fn norm(b: Block, lo: usize, hi: usize, g: []const f32) void {
        const H = b.m.cfg.enc.hidden;
        k.rmsnorm(b.n[lo * H .. hi * H], b.x[lo * H .. hi * H], H, g, b.m.cfg.enc.eps);
    }

    fn add(b: Block, lo: usize, hi: usize, f: f32) void {
        const H = b.m.cfg.enc.hidden;
        for (b.x[lo * H .. hi * H], b.y[lo * H .. hi * H]) |*a, v| a.* += f * v;
    }

    fn start(b: Block, lo: usize, hi: usize) void {
        b.norm(lo, hi, b.L.norm_ff[0]);
    }

    fn afterFf1(b: Block, lo: usize, hi: usize) void {
        b.add(lo, hi, b.m.cfg.enc.ff_scale);
        b.norm(lo, hi, b.L.norm_att);
    }

    /// The norm and the place of each head of q and k.
    fn heads(b: Block, lo: usize, hi: usize) void {
        const e = b.m.cfg.enc;
        const H = e.hidden;
        const hd = H / e.heads;
        headNorm(b.q[lo * H .. hi * H], hi - lo, H, e.heads, hd, b.L.q_norm, e.eps);
        headNorm(b.kk[lo * H .. hi * H], hi - lo, H, e.heads, hd, b.L.k_norm, e.eps);
        for (lo..hi) |t| for (0..e.heads) |h| {
            b.rope.apply(b.q[t * H + h * hd ..][0..hd], t);
            b.rope.apply(b.kk[t * H + h * hd ..][0..hd], t);
        };
    }

    fn afterAtt(b: Block, lo: usize, hi: usize) void {
        b.add(lo, hi, 1);
        b.norm(lo, hi, b.L.norm_conv);
    }

    fn glu(b: Block, lo: usize, hi: usize) void {
        const H = b.m.cfg.enc.hidden;
        for (lo..hi) |t| {
            const o = b.u[t * H ..][0..H];
            @memcpy(o, b.g[t * 2 * H + H ..][0..H]);
            k.gate(.glu, o, b.g[t * 2 * H ..][0..H]);
        }
    }

    fn conv(b: Block, lo: usize, hi: usize) void {
        const e = b.m.cfg.enc;
        const H = e.hidden;
        const pad = e.conv_kernel / 2;
        for (lo..hi) |t| {
            const o = b.n[t * H ..][0..H];
            @memset(o, 0);
            for (0..e.conv_kernel) |j| {
                if (t + j < pad or t + j - pad >= b.S) continue;
                k.tap(o, b.u[(t + j - pad) * H ..][0..H], b.L.dw[j * H ..][0..H]);
            }
            for (o, b.L.scale, b.L.shift) |*z, sc, sh| z.* = z.* * sc + sh;
            k.gate(.silu, o, &.{});
        }
    }

    fn afterConv(b: Block, lo: usize, hi: usize) void {
        b.add(lo, hi, 1);
        b.norm(lo, hi, b.L.norm_ff[1]);
    }

    fn afterFf2(b: Block, lo: usize, hi: usize) void {
        b.add(lo, hi, b.m.cfg.enc.ff_scale);
    }
};

/// The encoder: `frames` x mels features to S x decoder-width memory
/// (after the bridge). Gives S in `s_out`.
/// With `ctc`, also gives the log-probabilities of the CTC head
/// (S x ctc_vocab) in `ctc.*`.
pub fn encode(m: *const Model, gpa: std.mem.Allocator, ctx: k.Ctx, feats: []const f32, frames: usize, s_out: *usize, ctc: ?*?[]f32) ![]f32 {
    const e = m.cfg.enc;
    const C = e.channels;
    // Subsampling, channel-last.
    var T = (frames - 1) / 2 + 1;
    var F = (e.mels - 1) / 2 + 1;
    var cur = try gpa.alloc(f32, T * F * C);
    defer gpa.free(cur);
    k.rows(ctx, T, Conv{ .m = m, .in = feats, .out = cur, .T = frames, .F = e.mels, .w = m.sub_w0, .b = m.sub_b0 }, Conv.first);
    for (0..e.sub_layers - 1) |i| {
        const T2 = (T - 1) / 2 + 1;
        const F2 = (F - 1) / 2 + 1;
        const dw = try gpa.alloc(f32, T2 * F2 * C);
        defer gpa.free(dw);
        k.rows(ctx, T2, Conv{ .m = m, .in = cur, .out = dw, .T = T, .F = F, .w = m.sub_dw[i], .b = m.sub_dw_b[i] }, Conv.depth);
        const nxt = try gpa.alloc(f32, T2 * F2 * C);
        k.linear(ctx, nxt, dw, T2 * F2, m.sub_pw[i], m.sub_pw_b[i]);
        k.rows(ctx, T2, .{ nxt, F2 * C }, struct {
            fn gates(c: struct { []f32, usize }, lo: usize, hi: usize) void {
                k.gate(.silu, c[0][lo * c[1] .. hi * c[1]], &.{});
            }
        }.gates);
        gpa.free(cur);
        cur = nxt;
        T = T2;
        F = F2;
    }
    const S = T;
    s_out.* = S;
    const flat = try gpa.alloc(f32, S * C * F);
    defer gpa.free(flat);
    for (0..S) |t| for (0..F) |f| for (0..C) |c| {
        flat[t * C * F + c * F + f] = cur[(t * F + f) * C + c];
    };
    const H = e.hidden;
    const x = try gpa.alloc(f32, S * H);
    defer gpa.free(x);
    k.linear(ctx, x, flat, S, m.sub_out, m.sub_out_b);

    // Conformer blocks.
    const hd = H / e.heads;
    var rope = try k.Rope.init(gpa, S, hd, e.theta);
    defer rope.deinit(gpa);
    const wide = @max(e.inter, 2 * H);
    const n = try gpa.alloc(f32, S * H);
    defer gpa.free(n);
    const y = try gpa.alloc(f32, S * H);
    defer gpa.free(y);
    const g = try gpa.alloc(f32, S * wide);
    defer gpa.free(g);
    const u = try gpa.alloc(f32, S * wide);
    defer gpa.free(u);
    const q = try gpa.alloc(f32, S * H);
    defer gpa.free(q);
    const kk = try gpa.alloc(f32, S * H);
    defer gpa.free(kk);
    const v = try gpa.alloc(f32, S * H);
    defer gpa.free(v);
    const att = try gpa.alloc(f32, S * H);
    defer gpa.free(att);
    const scratch = try gpa.alloc(f32, e.heads * 8 * S);
    defer gpa.free(scratch);
    for (m.enc, 0..) |*L, li| {
        defer if (ctc) |out| if (m.ctc != null and li == m.cfg.ctc_layer.?) {
            out.* = ctcLogProbs(m, gpa, ctx, x, S) catch null;
        };
        if (ctx.stop) |f| if (f(ctx.stop_ctx)) return error.Stopped;
        const b: Block = .{ .m = m, .L = L, .rope = &rope, .S = S, .x = x, .n = n, .y = y, .q = q, .kk = kk, .g = g, .u = u };
        k.rows(ctx, S, b, Block.start);
        swiglu(ctx, L.ff[0], y, n, S, g, u);
        k.rows(ctx, S, b, Block.afterFf1);
        k.linear(ctx, q, n, S, L.q, null);
        k.linear(ctx, kk, n, S, L.kk, null);
        k.linear(ctx, v, n, S, L.v, null);
        k.rows(ctx, S, b, Block.heads);
        const at: k.Attn = .{ .q = q, .k = kk, .v = v, .out = att, .tq = S, .tk = S, .heads = e.heads, .kv_heads = e.heads, .dim = hd, .scratch = scratch };
        k.attention(ctx, &at);
        k.linear(ctx, y, att, S, L.o, L.o_b);
        k.rows(ctx, S, b, Block.afterAtt);
        k.linear(ctx, g, n, S, L.pw1, L.pw1_b);
        k.rows(ctx, S, b, Block.glu);
        k.rows(ctx, S, b, Block.conv);
        k.linear(ctx, y, n, S, L.pw2, L.pw2_b);
        k.rows(ctx, S, b, Block.afterConv);
        swiglu(ctx, L.ff[1], y, n, S, g, u);
        k.rows(ctx, S, b, Block.afterFf2);
    }
    k.rmsnorm(n, x, H, m.enc_norm, e.eps);
    const mem = try gpa.alloc(f32, S * m.cfg.dec.hidden);
    k.linear(ctx, mem, n, S, m.bridge, null);
    return mem;
}

fn ctcLogProbs(m: *const Model, gpa: std.mem.Allocator, ctx: k.Ctx, x: []const f32, S: usize) ![]f32 {
    const w = m.ctc.?;
    const out = try gpa.alloc(f32, S * w.rows);
    k.linear(ctx, out, x, S, w, m.ctc_b);
    @import("align.zig").logSoftmax(out, w.rows);
    return out;
}

/// The state of a decode: the key-value cache of each layer and the
/// keys and values of the cross-attention.
pub const Decoder = struct {
    m: *const Model,
    ctx: k.Ctx,
    S: usize,
    /// The most positions, and the most tokens of one `run`.
    max: usize,
    wide: usize,
    pos: usize = 0,
    arena: std.heap.ArenaAllocator,
    ck: [][]f32,
    cv: [][]f32,
    sk: [][]f32,
    sv: [][]f32,
    rope: k.Rope,
    x: []f32,
    n: []f32,
    q: []f32,
    o: []f32,
    t1: []f32,
    g: []f32,
    u: []f32,
    scratch: []f32,
    logits: []f32,

    pub fn init(m: *const Model, gpa: std.mem.Allocator, ctx: k.Ctx, mem: []const f32, S: usize, max: usize, wide: usize) !Decoder {
        const d = m.cfg.dec;
        const D = d.hidden;
        const qd = d.heads * d.head_dim;
        const kvd = d.kv_heads * d.head_dim;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        var s: Decoder = .{
            .m = m,
            .ctx = ctx,
            .S = S,
            .max = max,
            .wide = wide,
            .arena = undefined,
            .ck = try a.alloc([]f32, d.layers),
            .cv = try a.alloc([]f32, d.layers),
            .sk = try a.alloc([]f32, d.layers),
            .sv = try a.alloc([]f32, d.layers),
            .rope = try k.Rope.init(a, max, d.head_dim, d.theta),
            .x = try a.alloc(f32, wide * D),
            .n = try a.alloc(f32, wide * D),
            .q = try a.alloc(f32, wide * qd),
            .o = try a.alloc(f32, wide * qd),
            .t1 = try a.alloc(f32, wide * D),
            .g = try a.alloc(f32, wide * d.inter),
            .u = try a.alloc(f32, wide * d.inter),
            .scratch = try a.alloc(f32, 8 * d.heads * @max(S, max)),
            .logits = try a.alloc(f32, wide * d.vocab),
        };
        for (m.dec, 0..) |*L, i| {
            s.ck[i] = try a.alloc(f32, S * qd);
            s.cv[i] = try a.alloc(f32, S * qd);
            k.linear(ctx, s.ck[i], mem, S, L.ck, null);
            k.linear(ctx, s.cv[i], mem, S, L.cv, null);
            headNorm(s.ck[i], S, qd, d.heads, d.head_dim, L.ck_norm, d.eps);
            s.sk[i] = try a.alloc(f32, max * kvd);
            s.sv[i] = try a.alloc(f32, max * kvd);
        }
        s.arena = arena;
        return s;
    }

    pub fn deinit(s: *Decoder) void {
        s.arena.deinit();
    }

    /// Feeds `tokens` at the positions from `pos` on, in one go. Gives the
    /// token of the largest logit after each of the last `out.len` ones.
    /// Each row is the work of a feed of one token, with the same bits.
    pub fn run(s: *Decoder, tokens: []const u32, out: []u32) void {
        const m = s.m;
        const d = m.cfg.dec;
        const D = d.hidden;
        const qd = d.heads * d.head_dim;
        const kvd = d.kv_heads * d.head_dim;
        const p = s.pos;
        const T = tokens.len;
        std.debug.assert(p + T <= s.max and T <= s.wide and out.len <= T);
        const x = s.x[0 .. T * D];
        const n = s.n[0 .. T * D];
        for (tokens, 0..) |t, r| {
            std.debug.assert(t < d.vocab);
            m.embed.row(t, x[r * D ..][0..D]);
        }
        for (m.dec, 0..) |*L, i| {
            // Self-attention.
            k.rmsnorm(n, x, D, L.self_norm, d.eps);
            k.linear(s.ctx, s.q, n, T, L.sq, null);
            const kr = s.sk[i][p * kvd ..][0 .. T * kvd];
            const vr = s.sv[i][p * kvd ..][0 .. T * kvd];
            k.linear(s.ctx, kr, n, T, L.sk, null);
            k.linear(s.ctx, vr, n, T, L.sv, null);
            headNorm(s.q, T, qd, d.heads, d.head_dim, L.sq_norm, d.eps);
            headNorm(kr, T, kvd, d.kv_heads, d.head_dim, L.sk_norm, d.eps);
            for (0..T) |r| {
                for (0..d.heads) |h| s.rope.apply(s.q[r * qd + h * d.head_dim ..][0..d.head_dim], p + r);
                for (0..d.kv_heads) |h| s.rope.apply(kr[r * kvd + h * d.head_dim ..][0..d.head_dim], p + r);
            }
            const a1: k.Attn = .{ .q = s.q, .k = s.sk[i], .v = s.sv[i], .out = s.o, .tq = T, .tk = p + T, .heads = d.heads, .kv_heads = d.kv_heads, .dim = d.head_dim, .causal = true, .start = p, .scratch = s.scratch };
            k.attention(s.ctx, &a1);
            k.linear(s.ctx, s.t1, s.o, T, L.so, null);
            for (x, s.t1[0 .. T * D]) |*a, b| a.* += b;
            // Cross-attention.
            k.rmsnorm(n, x, D, L.cross_norm, d.eps);
            k.linear(s.ctx, s.q, n, T, L.cq, null);
            headNorm(s.q, T, qd, d.heads, d.head_dim, L.cq_norm, d.eps);
            const a2: k.Attn = .{ .q = s.q, .k = s.ck[i], .v = s.cv[i], .out = s.o, .tq = T, .tk = s.S, .heads = d.heads, .kv_heads = d.heads, .dim = d.head_dim, .scratch = s.scratch };
            k.attention(s.ctx, &a2);
            k.linear(s.ctx, s.t1, s.o, T, L.co, null);
            for (x, s.t1[0 .. T * D]) |*a, b| a.* += b;
            // MLP.
            k.rmsnorm(n, x, D, L.ffn_norm, d.eps);
            swiglu(s.ctx, L.ff, s.t1, n, T, s.g, s.u);
            for (x, s.t1[0 .. T * D]) |*a, b| a.* += b;
        }
        s.pos += T;
        const W = out.len;
        if (W == 0) return;
        k.rmsnorm(n[0 .. W * D], x[(T - W) * D ..], D, m.dec_norm, d.eps);
        k.linear(s.ctx, s.logits, n, W, m.embed, null);
        for (out, 0..) |*o, r| {
            const row = s.logits[r * d.vocab ..][0..d.vocab];
            o.* = @intCast(std.mem.indexOfMax(f32, row));
        }
    }
};
