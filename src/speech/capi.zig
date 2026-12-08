//! The C ABI of the speech core (`speech.zig`), for the C, Go, and Rust
//! bindings (bindings/c/ztcl/speech.h). It has no Tcl text: each call
//! goes to the same Zig functions as the Tcl command `ztcl::speech`.
//!
//! - A model is an opaque pointer. `ztcl_speech_load` takes the bytes
//!   of the three files, and the weights must stay alive until
//!   `ztcl_speech_close`. `ztcl_speech_load_dir` reads the config and the
//!   tokenizer of a folder and maps `model.safetensors` read-only (POSIX
//!   only). The C ABI has no folder jail: the caller picks the paths.
//! - Each call gives a status code (`ZTCL_SPEECH_OK` is 0), and
//!   `ztcl_speech_status_text` gives its text.
//! - A text or a segment list comes from the allocator of the library.
//!   The caller frees it with the matching free call.
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const speech = @import("speech.zig");
const fold = @import("fold.zig");
const stream = @import("stream.zig");

const gpa = std.heap.smp_allocator;
const can_map = builtin.os.tag == .linux or builtin.os.tag == .macos;

pub const Status = enum(c_int) {
    ok = 0,
    bad_argument = 1,
    out_of_memory = 2,
    unknown_family = 3,
    bad_config = 4,
    bad_tokenizer = 5,
    bad_weights = 6,
    bad_audio = 7,
    unknown_language = 8,
    too_long = 9,
    io = 10,
    unsupported = 11,
};

fn statusOf(e: anyerror) c_int {
    const s: Status = switch (e) {
        error.OutOfMemory => .out_of_memory,
        error.UnknownFamily => .unknown_family,
        error.BadConfig => .bad_config,
        error.BadTokenizer => .bad_tokenizer,
        error.BadWeights => .bad_weights,
        error.BadWav => .bad_audio,
        error.UnknownLanguage => .unknown_language,
        error.TooLong => .too_long,
        else => .io,
    };
    return @intFromEnum(s);
}

fn closeFd(fd: std.posix.fd_t) void {
    _ = std.posix.system.close(fd);
}

const Model = struct {
    m: *speech.Model,
    map: ?[]align(std.heap.page_size_min) const u8,
};

pub const Options = extern struct {
    /// A language code such as "en", or null to detect the language.
    language: ?[*:0]const u8 = null,
    /// "verbatim" (null) or "clean".
    mode: ?[*:0]const u8 = null,
    /// 0 for one thread.
    threads: u32 = 0,
};

pub const Segment = extern struct {
    start: f64,
    end: f64,
    text: [*]u8,
    len: usize,
};

fn optsOf(o: ?*const Options) speech.Options {
    var r: speech.Options = .{};
    if (o) |x| {
        if (x.language) |l| r.language = std.mem.span(l);
        if (x.mode) |m| r.mode = std.mem.span(m);
        r.threads = @max(1, x.threads);
    }
    return r;
}

fn bytes(p: ?*const anyopaque, n: usize) []const u8 {
    const q: [*]const u8 = @ptrCast(p orelse return &.{});
    return q[0..n];
}

export fn ztcl_speech_load(config: ?*const anyopaque, config_len: usize, tokenizer: ?*const anyopaque, tokenizer_len: usize, weights: ?*const anyopaque, weights_len: usize, out: ?*?*Model) c_int {
    const o = out orelse return @intFromEnum(Status.bad_argument);
    o.* = null;
    const m = speech.Model.load(gpa, bytes(config, config_len), bytes(tokenizer, tokenizer_len), bytes(weights, weights_len)) catch |e| return statusOf(e);
    const h = gpa.create(Model) catch {
        m.deinit();
        return @intFromEnum(Status.out_of_memory);
    };
    h.* = .{ .m = m, .map = null };
    o.* = h;
    return 0;
}

fn readAll(dir: std.posix.fd_t, name: [*:0]const u8) ![]u8 {
    const fd = try std.posix.openatZ(dir, name, .{ .CLOEXEC = true }, 0);
    defer closeFd(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [1 << 16]u8 = undefined;
    while (true) {
        const n = try std.posix.read(fd, &buf);
        if (n == 0) break;
        if (out.items.len + n > 64 << 20) return error.TooLong;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return out.toOwnedSlice(gpa);
}

export fn ztcl_speech_load_dir(path: ?[*:0]const u8, out: ?*?*Model) c_int {
    const o = out orelse return @intFromEnum(Status.bad_argument);
    o.* = null;
    const p = path orelse return @intFromEnum(Status.bad_argument);
    if (comptime !can_map) return @intFromEnum(Status.unsupported);
    const dir = std.posix.openatZ(std.posix.AT.FDCWD, p, .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return @intFromEnum(Status.io);
    defer closeFd(dir);
    const config = readAll(dir, "config.json") catch |e| return statusOf(e);
    defer gpa.free(config);
    const tok = readAll(dir, "tokenizer.json") catch |e| return statusOf(e);
    defer gpa.free(tok);
    const wfd = std.posix.openatZ(dir, "model.safetensors", .{ .CLOEXEC = true }, 0) catch return @intFromEnum(Status.io);
    defer closeFd(wfd);
    const rc = std.posix.system.lseek(wfd, 0, std.posix.SEEK.END);
    if (std.posix.errno(rc) != .SUCCESS) return @intFromEnum(Status.io);
    const end: u64 = @intCast(rc);
    if (end == 0 or end > std.math.maxInt(usize)) return @intFromEnum(Status.bad_weights);
    const map = std.posix.mmap(null, @intCast(end), .{ .READ = true }, .{ .TYPE = .PRIVATE }, wfd, 0) catch return @intFromEnum(Status.io);
    const m = speech.Model.load(gpa, config, tok, map) catch |e| {
        std.posix.munmap(map);
        return statusOf(e);
    };
    const h = gpa.create(Model) catch {
        m.deinit();
        std.posix.munmap(map);
        return @intFromEnum(Status.out_of_memory);
    };
    h.* = .{ .m = m, .map = map };
    // The alignment tokenizer of the word times, when the folder has one.
    if (readAll(dir, "alignment_tokenizer/tokenizer.json")) |al| {
        defer gpa.free(al);
        m.setAligner(al) catch |e| {
            ztcl_speech_close(h);
            return statusOf(e);
        };
    } else |_| {}
    o.* = h;
    return 0;
}

/// Sets the alignment tokenizer (the bytes of
/// `alignment_tokenizer/tokenizer.json`) of a model of `ztcl_speech_load`.
export fn ztcl_speech_set_aligner(h: ?*Model, text: ?*const anyopaque, len: usize) c_int {
    const m = h orelse return @intFromEnum(Status.bad_argument);
    m.m.setAligner(bytes(text, len)) catch |e| return statusOf(e);
    return 0;
}

/// 1 when the model can time words.
export fn ztcl_speech_can_time_words(h: ?*Model) c_int {
    const m = h orelse return 0;
    return @intFromBool(m.m.canTimeWords());
}

/// The timed words of the samples, as segments of one word each.
export fn ztcl_speech_words(h: ?*Model, samples: ?[*]const f32, n: usize, rate: u32, o: ?*const Options, out: ?*[*]Segment, count: ?*usize) c_int {
    const m = h orelse return @intFromEnum(Status.bad_argument);
    const p = out orelse return @intFromEnum(Status.bad_argument);
    const c = count orelse return @intFromEnum(Status.bad_argument);
    if (!m.m.canTimeWords()) return @intFromEnum(Status.unsupported);
    const x: []const f32 = if (samples) |s| s[0..n] else &.{};
    var opts = optsOf(o);
    opts.words = true;
    opts.fold = fold.word;
    const segs = runOpts(m, x, rate, opts) catch |e| return statusOf(e);
    defer speech.freeSegments(gpa, segs);
    var total: usize = 0;
    for (segs) |sg| total += sg.words.len;
    const list = gpa.alloc(Segment, total) catch return @intFromEnum(Status.out_of_memory);
    var i: usize = 0;
    for (segs) |*sg| {
        for (sg.words) |*w| {
            // The text moves to the list.
            list[i] = .{ .start = w.start, .end = w.end, .text = w.text.ptr, .len = w.text.len };
            w.text = &.{};
            i += 1;
        }
    }
    p.* = list.ptr;
    c.* = list.len;
    return 0;
}

export fn ztcl_speech_close(h: ?*Model) void {
    const x = h orelse return;
    x.m.deinit();
    if (comptime can_map) if (x.map) |m| std.posix.munmap(m);
    gpa.destroy(x);
}

/// Mono samples at `rate` (0 means 16000) to segments.
fn run(h: *Model, x: []const f32, rate: u32, o: ?*const Options) ![]speech.Segment {
    return runOpts(h, x, rate, optsOf(o));
}

fn runOpts(h: *Model, x: []const f32, rate: u32, o: speech.Options) ![]speech.Segment {
    const r = if (rate == 0) speech.rate else rate;
    if (r == speech.rate) return h.m.transcribe(gpa, x, o);
    const y = try speech.resample(gpa, x, r);
    defer gpa.free(y);
    return h.m.transcribe(gpa, y, o);
}

fn runWav(h: *Model, wav: []const u8, o: ?*const Options) ![]speech.Segment {
    const x = try speech.monoOfWav(gpa, wav);
    defer gpa.free(x);
    return h.m.transcribe(gpa, x, optsOf(o));
}

fn joined(segs: []speech.Segment, text: *[*]u8, len: *usize) !void {
    defer speech.freeSegments(gpa, segs);
    const s = try speech.join(gpa, segs);
    text.* = s.ptr;
    len.* = s.len;
}

export fn ztcl_speech_transcribe(h: ?*Model, samples: ?[*]const f32, n: usize, rate: u32, o: ?*const Options, text: ?*[*]u8, len: ?*usize) c_int {
    const m = h orelse return @intFromEnum(Status.bad_argument);
    const t = text orelse return @intFromEnum(Status.bad_argument);
    const l = len orelse return @intFromEnum(Status.bad_argument);
    const x: []const f32 = if (samples) |s| s[0..n] else &.{};
    const segs = run(m, x, rate, o) catch |e| return statusOf(e);
    joined(segs, t, l) catch |e| return statusOf(e);
    return 0;
}

export fn ztcl_speech_transcribe_wav(h: ?*Model, wav: ?*const anyopaque, wav_len: usize, o: ?*const Options, text: ?*[*]u8, len: ?*usize) c_int {
    const m = h orelse return @intFromEnum(Status.bad_argument);
    const t = text orelse return @intFromEnum(Status.bad_argument);
    const l = len orelse return @intFromEnum(Status.bad_argument);
    const segs = runWav(m, bytes(wav, wav_len), o) catch |e| return statusOf(e);
    joined(segs, t, l) catch |e| return statusOf(e);
    return 0;
}

fn segList(segs: []speech.Segment, out: *[*]Segment, count: *usize) !void {
    defer gpa.free(segs);
    defer for (segs) |sg| {
        for (sg.words) |w| gpa.free(w.text);
        gpa.free(sg.words);
    };
    errdefer for (segs) |sg| gpa.free(sg.text);
    const list = try gpa.alloc(Segment, segs.len);
    for (list, segs) |*d, s| d.* = .{ .start = s.start, .end = s.end, .text = s.text.ptr, .len = s.text.len };
    out.* = list.ptr;
    count.* = list.len;
}

export fn ztcl_speech_segments(h: ?*Model, samples: ?[*]const f32, n: usize, rate: u32, o: ?*const Options, out: ?*[*]Segment, count: ?*usize) c_int {
    const m = h orelse return @intFromEnum(Status.bad_argument);
    const p = out orelse return @intFromEnum(Status.bad_argument);
    const c = count orelse return @intFromEnum(Status.bad_argument);
    const x: []const f32 = if (samples) |s| s[0..n] else &.{};
    const segs = run(m, x, rate, o) catch |e| return statusOf(e);
    segList(segs, p, c) catch |e| return statusOf(e);
    return 0;
}

export fn ztcl_speech_free_text(text: ?[*]u8, len: usize) void {
    if (text) |t| gpa.free(t[0..len]);
}

export fn ztcl_speech_free_segments(segs: ?[*]Segment, count: usize) void {
    const s = segs orelse return;
    for (s[0..count]) |x| gpa.free(x.text[0..x.len]);
    gpa.free(s[0..count]);
}

// ---- Live text (stream.zig) ----

pub const StreamConfig = extern struct {
    /// The rate of the samples of feed; 0 means 16000.
    rate: u32 = 0,
    /// The time between two passes, and the silence of an endpoint, in
    /// milliseconds; 0 means the default (600 and 400).
    step_ms: u32 = 0,
    silence_ms: u32 = 0,
};

pub const StreamResult = extern struct {
    /// 1 for a final text, 0 for a partial text.
    final: c_int,
    start: f64,
    end: f64,
    text: [*]u8,
    len: usize,
};

/// A stream, its results that wait for `next`, and the copies of the
/// texts of the options, which the worker reads.
const Stream = struct {
    s: *stream.Stream,
    queue: std.ArrayList(stream.Result) = .empty,
    head: usize = 0,
    language: ?[]u8 = null,
    mode: ?[]u8 = null,
};

export fn ztcl_speech_stream_open(h: ?*Model, c: ?*const StreamConfig, o: ?*const Options, out: ?*?*Stream) c_int {
    const m = h orelse return @intFromEnum(Status.bad_argument);
    const res = out orelse return @intFromEnum(Status.bad_argument);
    const x = gpa.create(Stream) catch return @intFromEnum(Status.out_of_memory);
    x.* = .{ .s = undefined };
    var cfg: stream.Config = .{ .opts = .{ .threads = 1 } };
    if (o) |op| {
        cfg.opts.threads = @max(1, op.threads);
        if (op.language) |l| x.language = gpa.dupe(u8, std.mem.span(l)) catch null;
        if (op.mode) |md| x.mode = gpa.dupe(u8, std.mem.span(md)) catch null;
    }
    cfg.opts.language = x.language;
    if (x.mode) |md| cfg.opts.mode = md;
    if (c) |cc| {
        if (cc.rate != 0) cfg.rate = cc.rate;
        if (cc.step_ms != 0) cfg.step_ms = cc.step_ms;
        if (cc.silence_ms != 0) cfg.silence_ms = cc.silence_ms;
    }
    if (cfg.rate < 1000 or cfg.rate > 384000) {
        freeStream(x);
        return @intFromEnum(Status.bad_argument);
    }
    x.s = stream.Stream.open(gpa, m.m, cfg) catch {
        freeStream(x);
        return @intFromEnum(Status.out_of_memory);
    };
    res.* = x;
    return 0;
}

fn freeStream(x: *Stream) void {
    for (x.queue.items[x.head..]) |r| gpa.free(r.text);
    x.queue.deinit(gpa);
    if (x.language) |l| gpa.free(l);
    if (x.mode) |md| gpa.free(md);
    gpa.destroy(x);
}

/// Adds mono samples. It does not wait for the worker.
export fn ztcl_speech_stream_feed(h: ?*Stream, samples: ?[*]const f32, n: usize) c_int {
    const x = h orelse return @intFromEnum(Status.bad_argument);
    const p = samples orelse return if (n == 0) 0 else @intFromEnum(Status.bad_argument);
    x.s.feed(p[0..n]) catch |e| return statusOf(e);
    return 0;
}

/// Ends the utterance at the end of the samples, and waits for its text.
export fn ztcl_speech_stream_flush(h: ?*Stream) c_int {
    const x = h orelse return @intFromEnum(Status.bad_argument);
    x.s.flush() catch |e| return statusOf(e);
    return 0;
}

/// The next result, after a wait of at most `timeout_ms`. `*got` is 1
/// with a result, else 0. Free the text with ztcl_speech_free_text.
export fn ztcl_speech_stream_next(h: ?*Stream, timeout_ms: u32, out: ?*StreamResult, got: ?*c_int) c_int {
    const x = h orelse return @intFromEnum(Status.bad_argument);
    const r = out orelse return @intFromEnum(Status.bad_argument);
    const g = got orelse return @intFromEnum(Status.bad_argument);
    g.* = 0;
    if (x.head == x.queue.items.len) {
        x.queue.clearRetainingCapacity();
        x.head = 0;
        if (!x.s.ready() and timeout_ms > 0) x.s.wait(@as(u64, timeout_ms) * std.time.ns_per_ms);
        x.s.take(&x.queue) catch return @intFromEnum(Status.out_of_memory);
        if (x.queue.items.len == 0) return 0;
    }
    const item = x.queue.items[x.head];
    x.head += 1;
    r.* = .{ .final = @intFromBool(item.kind == .final), .start = item.start, .end = item.end, .text = item.text.ptr, .len = item.text.len };
    g.* = 1;
    return 0;
}

/// Stops the worker and frees the stream. Close each stream of a model
/// before ztcl_speech_close of the model.
export fn ztcl_speech_stream_close(h: ?*Stream) void {
    const x = h orelse return;
    x.s.close();
    freeStream(x);
}

/// The family of the model, as a static string.
export fn ztcl_speech_family(h: ?*Model) [*:0]const u8 {
    const m = h orelse return "";
    return switch (m.m.family) {
        inline else => |f| @tagName(f),
    };
}

export fn ztcl_speech_parameters(h: ?*Model) u64 {
    return if (h) |m| m.m.params else 0;
}

export fn ztcl_speech_status_text(code: c_int) [*:0]const u8 {
    const s = std.enums.fromInt(Status, code) orelse return "unknown status";
    return switch (s) {
        .ok => "ok",
        .bad_argument => "a required argument is null",
        .out_of_memory => "out of memory",
        .unknown_family => "the model is of no known family",
        .bad_config => "config.json is not valid for its family",
        .bad_tokenizer => "tokenizer.json is not valid",
        .bad_weights => "the weights are not valid for the config",
        .bad_audio => "the audio is not a WAV file of PCM or float",
        .unknown_language => "unknown language",
        .too_long => "the audio or a file is too long",
        .io => "a file could not be read",
        .unsupported => "the call is not available on this platform",
    };
}
