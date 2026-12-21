//! The live transcript of a stream of samples: `MODEL stream` of
//! `ztcl::speech` and `ztcl_speech_stream_*` of the C ABI
//! (docs/modules/speech.md, "Live text").
//!
//! The caller gives blocks of mono samples with `feed`. A worker thread
//! does all the work, so `feed` only copies the block under a lock and
//! wakes the worker. The worker puts its results on a queue, and the
//! caller takes them with `take`.
//!
//! The algorithm of the worker:
//! 1. A streaming resampler takes the samples to 16 kHz: a box filter of
//!    the width of the ratio, then linear interpolation. The state goes
//!    from block to block.
//! 2. A voice detector looks at each frame of 20 ms. It keeps a floor
//!    of the noise from the frames with no voice. A frame has voice when
//!    its RMS is over 3 times the floor (and over 0.01), or when its RMS
//!    is over 2 times the floor and over half of its sign changes are
//!    between samples (the hiss of "s" and "f"). Two frames with voice
//!    in a row start an utterance. The utterance keeps the 300 ms before
//!    its start.
//! 3. While the utterance continues, the worker decodes all of its audio
//!    again after each `step_ms` of new audio. It runs a pass only when
//!    it has no more input to read, and only when the time of the last
//!    pass, scaled to the new length, is under 2 steps. So a slow model
//!    makes fewer passes, and the pass of the endpoint does not wait.
//! 4. Local agreement: the words that two passes in a row give at the
//!    same start of the text are stable. The stable words go out as a
//!    final result. The words after them go out as a partial result.
//! 5. An endpoint comes after `silence_ms` of frames with no voice, or
//!    when the utterance is `max_ms` long. The text of the endpoint is a
//!    decode of the utterance up to 200 ms after its last frame with
//!    voice. Its words after the stable words go out as a final result,
//!    which ends at the last frame with voice. Then a new utterance can
//!    start.
//! 6. The pass of the endpoint starts early: after 200 ms of frames with
//!    no voice, when the last pass, scaled to the length, ends within
//!    the rest of `silence_ms`, the worker decodes the utterance up to
//!    that frame, the same audio as the endpoint. When the silence reaches `silence_ms`
//!    and no voice came in the meantime, the endpoint uses that text and
//!    makes no pass. A frame with voice drops the early text. After the
//!    voice stops, no partial pass starts, so a partial pass does not
//!    delay the early pass. On a fast machine, the latency from the end
//!    of the voice to the final text is then `silence_ms`. On a slow
//!    machine it is `silence_ms` and one pass.
//! 7. With `whole`, the words of a pass all go out as a partial result,
//!    and the endpoint gives one result of the kind `end` with the text of
//!    the whole utterance: no text is final before the end of the
//!    utterance.
//! 8. `flush` makes an endpoint at the end of the audio that the caller
//!    gave, and waits until the worker has done it.
//!
//! The words of two passes compare with no case and with no punctuation
//! at their ends. Memory of the worker comes from `gpa`. The input that
//! waits has a bound of `max_inbox` samples; `feed` gives
//! `error.TooLong` past it. Each pass adds its multiply-adds to `madds`,
//! so the caller can charge them.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const builtin = @import("builtin");
const speech = @import("speech.zig");
const thread = @import("../thread.zig");

const rate = speech.rate;
const frame = rate / 50;

/// The most samples at 16 kHz that wait for the worker: 10 minutes.
pub const max_inbox = 600 * rate;

pub const Config = struct {
    /// The time of new audio between two passes of an utterance.
    step_ms: u32 = 600,
    /// The silence that ends an utterance.
    silence_ms: u32 = 300,
    /// One `end` result with the text of each utterance at its endpoint,
    /// and no final result before it.
    whole: bool = false,
    /// The longest utterance. Whisper reads at most 30 s.
    max_ms: u32 = 25_000,
    /// The rate of the samples of `feed`.
    rate: u32 = rate,
    /// The language, the mode, and the threads of each pass. The stream
    /// sets `charge`.
    opts: speech.Options = .{},
};

/// `end` is the whole text of an utterance at its endpoint, with `whole`.
pub const Kind = enum { partial, final, end };

pub const Result = struct {
    kind: Kind,
    text: []u8,
    /// The times in seconds of the audio of the stream: the start of the
    /// utterance, and the end of the audio of the pass.
    start: f64,
    end: f64,
    /// The end of the last frame with voice, in seconds of the stream.
    voiced: f64 = 0,
};

pub const Stream = struct {
    gpa: std.mem.Allocator,
    model: *const speech.Model,
    cfg: Config,
    lock: thread.Lock = .{},
    /// Wakes the worker, and wakes a caller of `flush` or `wait`.
    work: thread.Event = .{},
    news: thread.Event = .{},
    // Under `lock`.
    inbox: std.ArrayList(f32) = .empty,
    flush_want: u32 = 0,
    flush_done: u32 = 0,
    stop: bool = false,
    out: std.ArrayList(Result) = .empty,
    failure: ?anyerror = null,
    passes: u32 = 0,
    pass_ns: u64 = 0,
    // Atomic.
    madds: std.atomic.Value(usize) = .init(0),
    worker: ?std.Thread = null,
    // The resampler, on the thread of `feed`.
    rs_pos: f64 = 0,
    rs_last: f32 = 0,
    rs_acc: f32 = 0,
    rs_n: u32 = 0,
    // The worker only.
    utt: std.ArrayList(f32) = .empty,
    /// The sample of the stream at utt[0], and the count of samples seen.
    utt_at: u64 = 0,
    seen: u64 = 0,
    part: [frame]f32 = undefined,
    part_len: usize = 0,
    noise: f32 = 0.002,
    run: u32 = 0,
    talking: bool = false,
    quiet: u64 = 0,
    /// utt.len at the last voiced frame and at the last pass.
    voiced_end: usize = 0,
    passed: usize = 0,
    prev: std.ArrayList([]u8) = .empty,
    stable: usize = 0,
    /// The samples and the time of the last pass.
    last_n: usize = 0,
    last_ns: u64 = 0,
    /// The words of the early pass of the endpoint, over utt[0..early_n].
    /// `early_n` is 0 when there is no early pass.
    early: std.ArrayList([]u8) = .empty,
    early_n: usize = 0,
    /// The decoder of the tests: the text of the first n samples of the
    /// utterance, in place of the model.
    fake: ?*const fn (n: usize) []const u8 = null,

    /// A stream on `model`, which must stay alive until `close`.
    pub fn open(gpa: std.mem.Allocator, model: *const speech.Model, cfg: Config) !*Stream {
        const s = try gpa.create(Stream);
        s.* = .{ .gpa = gpa, .model = model, .cfg = cfg };
        s.cfg.opts.charge = charge;
        s.cfg.opts.charge_ctx = s;
        s.cfg.opts.words = false;
        if (comptime builtin.single_threaded) return s;
        s.worker = std.Thread.spawn(.{}, loop, .{s}) catch {
            gpa.destroy(s);
            return error.OutOfMemory;
        };
        return s;
    }

    /// Stops the worker and frees the stream. The results that wait go.
    pub fn close(s: *Stream) void {
        s.lock.lock();
        s.stop = true;
        s.lock.unlock();
        s.work.signal();
        if (s.worker) |t| t.join();
        for (s.out.items) |r| s.gpa.free(r.text);
        s.out.deinit(s.gpa);
        s.inbox.deinit(s.gpa);
        s.utt.deinit(s.gpa);
        s.dropWords();
        s.prev.deinit(s.gpa);
        s.dropEarly();
        s.early.deinit(s.gpa);
        s.gpa.destroy(s);
    }

    fn charge(ctx: ?*anyopaque, n: usize) anyerror!void {
        const s: *Stream = @ptrCast(@alignCast(ctx.?));
        _ = s.madds.fetchAdd(n, .monotonic);
    }

    /// The multiply-adds since the last call.
    pub fn takeMadds(s: *Stream) usize {
        return s.madds.swap(0, .monotonic);
    }

    /// Adds mono samples at the rate of the config. It does not wait for
    /// the worker.
    pub fn feed(s: *Stream, x: []const f32) !void {
        s.lock.lock();
        defer s.lock.unlock();
        if (s.failure) |e| return e;
        const r = s.cfg.rate;
        if (r == rate) {
            if (s.inbox.items.len + x.len > max_inbox) return error.TooLong;
            try s.inbox.appendSlice(s.gpa, x);
        } else {
            const step = @as(f64, @floatFromInt(r)) / rate;
            const width: u32 = @max(1, @as(u32, @intFromFloat(@floor(step))));
            try s.inbox.ensureUnusedCapacity(s.gpa, @as(usize, @intFromFloat(@as(f64, @floatFromInt(x.len)) / step)) + 2);
            if (s.inbox.items.len + x.len / @max(1, width) > max_inbox) return error.TooLong;
            for (x) |v| {
                // The box filter: the mean of each `width` samples.
                s.rs_acc += v;
                s.rs_n += 1;
                if (s.rs_n < width) continue;
                const y = s.rs_acc / @as(f32, @floatFromInt(s.rs_n));
                s.rs_acc = 0;
                s.rs_n = 0;
                // Linear interpolation from rs_last to y, on a grid of
                // `step / width` filtered samples.
                const grid = step / @as(f64, @floatFromInt(width));
                while (s.rs_pos < 1) : (s.rs_pos += grid) {
                    const t: f32 = @floatCast(s.rs_pos);
                    try s.inbox.append(s.gpa, s.rs_last + (y - s.rs_last) * t);
                }
                s.rs_pos -= 1;
                s.rs_last = y;
            }
        }
        s.work.signal();
    }

    /// Makes an endpoint at the end of the audio of `feed`, and waits
    /// until the worker has done it and has put its results on the queue.
    pub fn flush(s: *Stream) !void {
        s.lock.lock();
        defer s.lock.unlock();
        s.flush_want +%= 1;
        const want = s.flush_want;
        s.work.signal();
        if (comptime builtin.single_threaded) {
            s.lock.unlock();
            _ = s.turn();
            s.lock.lock();
        }
        while (s.flush_done != want and s.failure == null) s.news.wait(&s.lock, thread.slice_ns);
        if (s.failure) |e| return e;
    }

    /// Moves the results that wait into `out`, in order. The caller owns
    /// their texts, from `gpa`.
    pub fn take(s: *Stream, out: *std.ArrayList(Result)) !void {
        s.lock.lock();
        defer s.lock.unlock();
        try out.appendSlice(s.gpa, s.out.items);
        s.out.clearRetainingCapacity();
    }

    /// True when results wait.
    pub fn ready(s: *Stream) bool {
        s.lock.lock();
        defer s.lock.unlock();
        return s.out.items.len > 0;
    }

    /// Waits at most `ns` nanoseconds for a result.
    pub fn wait(s: *Stream, ns: u64) void {
        s.lock.lock();
        defer s.lock.unlock();
        if (s.out.items.len == 0 and s.failure == null) s.news.wait(&s.lock, ns);
    }

    pub const Info = struct { passes: u32, pass_ns: u64, seconds: f64, failure: ?anyerror };

    pub fn info(s: *Stream) Info {
        s.lock.lock();
        defer s.lock.unlock();
        return .{ .passes = s.passes, .pass_ns = s.pass_ns, .seconds = @as(f64, @floatFromInt(s.seen)) / rate, .failure = s.failure };
    }

    fn loop(s: *Stream) void {
        while (s.turn()) {}
    }

    /// One turn of the worker. Gives false when the stream stops.
    fn turn(s: *Stream) bool {
        var input: std.ArrayList(f32) = .empty;
        defer input.deinit(s.gpa);
        s.lock.lock();
        while (s.inbox.items.len == 0 and !s.stop and s.flush_want == s.flush_done) {
            if (comptime builtin.single_threaded) {
                s.lock.unlock();
                return false;
            }
            s.work.wait(&s.lock, thread.slice_ns);
        }
        if (s.stop) {
            s.lock.unlock();
            return false;
        }
        std.mem.swap(std.ArrayList(f32), &input, &s.inbox);
        const want = s.flush_want;
        s.lock.unlock();
        s.consume(input.items, want != s.flush_done) catch |e| {
            s.lock.lock();
            s.failure = e;
            s.flush_done = want;
            s.lock.unlock();
            s.news.signal();
            return false;
        };
        if (want != s.flush_done) {
            s.lock.lock();
            s.flush_done = want;
            s.lock.unlock();
            s.news.signal();
        }
        return true;
    }

    fn consume(s: *Stream, x: []const f32, flushing: bool) !void {
        var i: usize = 0;
        while (i < x.len) {
            const n = @min(frame - s.part_len, x.len - i);
            @memcpy(s.part[s.part_len..][0..n], x[i..][0..n]);
            s.part_len += n;
            i += n;
            if (s.part_len == frame) {
                s.part_len = 0;
                try s.onFrame(&s.part);
            }
        }
        if (flushing) {
            if (s.part_len > 0) {
                try s.utt.appendSlice(s.gpa, s.part[0..s.part_len]);
                s.seen += s.part_len;
                s.part_len = 0;
            }
            if (s.talking) try s.endpoint();
            s.utt.clearRetainingCapacity();
            s.utt_at = s.seen;
            return;
        }
        if (s.talking and s.quiet < tail and s.utt.items.len >= s.passed + s.cfg.step_ms * (rate / 1000) and s.cheap(s.utt.items.len)) try s.pass();
    }

    fn onFrame(s: *Stream, f: *const [frame]f32) !void {
        var e: f32 = 0;
        var flips: u32 = 0;
        for (f, 0..) |v, j| {
            e += v * v;
            if (j > 0 and (v >= 0) != (f[j - 1] >= 0)) flips += 1;
        }
        const rms = @sqrt(e / frame);
        const zcr = @as(f32, @floatFromInt(flips)) / frame;
        const voice = (rms > 3 * s.noise and rms > 0.01) or (rms > 2 * s.noise and rms > 0.005 and zcr > 0.5);
        if (!voice) s.noise = 0.95 * s.noise + 0.05 * @max(rms, 0.0005);
        try s.utt.appendSlice(s.gpa, f);
        s.seen += frame;
        if (!s.talking) {
            s.run = if (voice) s.run + 1 else 0;
            if (s.run >= 2) {
                s.talking = true;
                s.quiet = 0;
                s.voiced_end = s.utt.items.len;
                s.passed = 0;
            } else {
                // Keep 300 ms before the start.
                const keep = 15 * frame;
                if (s.utt.items.len > 2 * keep) {
                    const cut = s.utt.items.len - keep;
                    std.mem.copyForwards(f32, s.utt.items[0..keep], s.utt.items[cut..]);
                    s.utt.shrinkRetainingCapacity(keep);
                }
                s.utt_at = s.seen - s.utt.items.len;
            }
            return;
        }
        if (voice) {
            s.quiet = 0;
            s.voiced_end = s.utt.items.len;
            s.dropEarly();
        } else s.quiet += frame;
        const ending = s.quiet >= s.cfg.silence_ms * (rate / 1000) or s.utt.items.len >= s.cfg.max_ms * (rate / 1000);
        if (!ending and s.quiet >= tail and s.early_n == 0 and s.quick(s.endN())) try s.earlyPass();
        if (ending) {
            try s.endpoint();
            s.utt.clearRetainingCapacity();
            s.utt_at = s.seen;
            s.run = 0;
        }
    }

    /// True when a pass over `n` samples can end within 2 steps, from
    /// the time of the last pass. A slow model or a busy machine then
    /// makes no partial pass, and the pass of the endpoint starts sooner.
    fn cheap(s: *const Stream, n: usize) bool {
        if (s.last_n == 0) return true;
        const est = @as(f64, @floatFromInt(s.last_ns)) * @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(s.last_n));
        return est < 2e6 * @as(f64, @floatFromInt(s.cfg.step_ms));
    }

    /// True when a pass over `n` samples can end before the endpoint,
    /// from the time of the last pass: within `silence_ms` less `tail`.
    /// The early pass runs only then, so a slow model or a busy machine
    /// does not lose a full pass at each short pause.
    fn quick(s: *const Stream, n: usize) bool {
        if (s.last_n == 0) return false;
        const est = @as(f64, @floatFromInt(s.last_ns)) * @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(s.last_n));
        const rest_ms = @as(f64, @floatFromInt(s.cfg.silence_ms)) - @as(f64, @floatFromInt(tail / (rate / 1000)));
        return est < 1e6 * rest_ms;
    }

    fn secs(n: u64) f64 {
        return @as(f64, @floatFromInt(n)) / rate;
    }

    /// The words of one pass over utt[0..n].
    fn decode(s: *Stream, n: usize, words: *std.ArrayList([]u8)) !void {
        if (s.fake) |f| {
            var it = std.mem.tokenizeAny(u8, f(n), " ");
            while (it.next()) |w| try words.append(s.gpa, try s.gpa.dupe(u8, w));
            s.last_n = n;
            s.last_ns = 1;
            return;
        }
        const t0 = thread.nowNs();
        const segs = try s.model.transcribe(s.gpa, s.utt.items[0..n], s.cfg.opts);
        defer speech.freeSegments(s.gpa, segs);
        const dt: u64 = @intCast(@max(0, thread.nowNs() - t0));
        s.last_n = n;
        s.last_ns = dt;
        s.lock.lock();
        s.passes += 1;
        s.pass_ns = dt;
        s.lock.unlock();
        for (segs) |sg| {
            var it = std.mem.tokenizeAny(u8, sg.text, " \t\n");
            while (it.next()) |w| try words.append(s.gpa, try s.gpa.dupe(u8, w));
        }
    }

    fn same(a: []const u8, b: []const u8) bool {
        const x = std.mem.trim(u8, a, ".,!?;:\"'");
        const y = std.mem.trim(u8, b, ".,!?;:\"'");
        return std.ascii.eqlIgnoreCase(x, y);
    }

    fn post(s: *Stream, kind: Kind, words: []const []u8, end: usize) !void {
        if (words.len == 0 and kind != .partial) return;
        const text = try std.mem.join(s.gpa, " ", words);
        errdefer s.gpa.free(text);
        s.lock.lock();
        defer s.lock.unlock();
        try s.out.append(s.gpa, .{ .kind = kind, .text = text, .start = secs(s.utt_at), .end = secs(s.utt_at + end), .voiced = secs(s.utt_at + s.voiced_end) });
        s.news.signal();
    }

    /// A pass of the utterance that goes on: local agreement.
    fn pass(s: *Stream) !void {
        const n = s.utt.items.len;
        s.passed = n;
        var words: std.ArrayList([]u8) = .empty;
        defer {
            for (words.items) |w| s.gpa.free(w);
            words.deinit(s.gpa);
        }
        try s.decode(n, &words);
        var agree: usize = 0;
        while (agree < words.items.len and agree < s.prev.items.len and same(words.items[agree], s.prev.items[agree])) agree += 1;
        if (agree > s.stable and !s.cfg.whole) {
            try s.post(.final, words.items[s.stable..agree], n);
            s.stable = agree;
        }
        if (s.stable < words.items.len) try s.post(.partial, words.items[s.stable..], n);
        s.dropWords();
        std.mem.swap(std.ArrayList([]u8), &s.prev, &words);
    }

    /// The audio after the last frame with voice that the pass of the
    /// endpoint reads: 200 ms.
    const tail = 10 * frame;

    /// The count of samples that the pass of the endpoint reads.
    fn endN(s: *const Stream) usize {
        return @min(s.utt.items.len, s.voiced_end + tail);
    }

    /// The pass of the endpoint, early: after `tail` of silence.
    fn earlyPass(s: *Stream) !void {
        const n = s.endN();
        s.dropEarly();
        if (n >= rate / 10) try s.decode(n, &s.early);
        s.early_n = @max(n, 1);
    }

    fn dropEarly(s: *Stream) void {
        for (s.early.items) |w| s.gpa.free(w);
        s.early.clearRetainingCapacity();
        s.early_n = 0;
    }

    /// The end of the utterance: the words of the pass of the endpoint
    /// after the stable words go out as final. The pass is the early
    /// pass when it read the same samples.
    fn endpoint(s: *Stream) !void {
        const n = s.endN();
        var words: std.ArrayList([]u8) = .empty;
        defer {
            for (words.items) |w| s.gpa.free(w);
            words.deinit(s.gpa);
        }
        if (s.early_n == @max(n, 1)) {
            std.mem.swap(std.ArrayList([]u8), &words, &s.early);
        } else if (n >= rate / 10) try s.decode(n, &words);
        s.dropEarly();
        if (s.stable < words.items.len) try s.post(if (s.cfg.whole) .end else .final, words.items[s.stable..], @min(n, s.voiced_end));
        s.dropWords();
        s.stable = 0;
        s.talking = false;
        s.passed = 0;
    }

    fn dropWords(s: *Stream) void {
        for (s.prev.items) |w| s.gpa.free(w);
        s.prev.clearRetainingCapacity();
    }
};

test "stream: the voice detector finds a tone between two silences" {
    // No model: `decode` is not reached when the tone is shorter than a
    // pass, so a stream with no model checks the detector only.
    var s: Stream = .{ .gpa = std.testing.allocator, .model = undefined, .cfg = .{ .step_ms = 60_000, .silence_ms = 300 } };
    defer {
        s.utt.deinit(s.gpa);
        s.prev.deinit(s.gpa);
    }
    var f: [frame]f32 = @splat(0);
    for (0..10) |_| try s.onFrame(&f);
    try std.testing.expect(!s.talking);
    for (&f, 0..) |*v, j| v.* = 0.2 * @sin(@as(f32, @floatFromInt(j)) * 0.3);
    for (0..3) |_| try s.onFrame(&f);
    try std.testing.expect(s.talking);
}

test "stream: silence through the worker thread gives no result" {
    const s = try Stream.open(std.heap.smp_allocator, undefined, .{ .rate = 48000 });
    defer s.close();
    const z: [960]f32 = @splat(0);
    for (0..50) |_| try s.feed(&z);
    try s.flush();
    var list: std.ArrayList(Result) = .empty;
    defer list.deinit(std.heap.smp_allocator);
    try s.take(&list);
    try std.testing.expectEqual(@as(usize, 0), list.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), s.info().seconds, 0.03);
}

test "stream: the early pass of the endpoint runs only when it ends in time" {
    var s: Stream = .{ .gpa = std.testing.allocator, .model = undefined, .cfg = .{ .silence_ms = 300 } };
    // No pass yet: no estimate, no early pass.
    try std.testing.expect(!s.quick(2 * rate));
    // A pass of 1 s took 40 ms: 2 s take 80 ms, within 300 - 200 ms.
    s.last_n = rate;
    s.last_ns = 40 * std.time.ns_per_ms;
    try std.testing.expect(s.quick(2 * rate));
    // A pass of 1 s took 60 ms: 2 s take 120 ms, past the rest.
    s.last_ns = 60 * std.time.ns_per_ms;
    try std.testing.expect(!s.quick(2 * rate));
    // The endpoint reads 200 ms after the last frame with voice, within
    // the utterance.
    try s.utt.appendNTimes(s.gpa, 0, rate);
    defer s.utt.deinit(s.gpa);
    s.voiced_end = rate / 2;
    try std.testing.expectEqual(rate / 2 + Stream.tail, s.endN());
    s.voiced_end = rate;
    try std.testing.expectEqual(@as(usize, rate), s.endN());
}

/// The fake text of the test of `whole`: a word for each 200 ms.
fn fakeWords(n: usize) []const u8 {
    const all = "a b c d e f g h i j k l m n o p q r s t";
    const k = @min(n / (rate / 5), 20);
    return if (k == 0) "" else all[0 .. 2 * k - 1];
}

test "stream: with whole, each utterance gives one end after its silence and no final" {
    const gpa = std.testing.allocator;
    var s: Stream = .{ .gpa = gpa, .model = undefined, .cfg = .{ .step_ms = 300, .silence_ms = 400, .whole = true }, .fake = fakeWords };
    defer {
        for (s.out.items) |r| gpa.free(r.text);
        s.out.deinit(gpa);
        s.utt.deinit(gpa);
        s.dropWords();
        s.prev.deinit(gpa);
        s.dropEarly();
        s.early.deinit(gpa);
    }
    var tone: [frame]f32 = undefined;
    for (&tone, 0..) |*v, j| v.* = 0.2 * @sin(@as(f32, @floatFromInt(j)) * 0.3);
    const quiet: [frame]f32 = @splat(0);
    // Two utterances of 1.5 s and 1 s, each after 1 s of silence and
    // with 1 s of silence after it: frames of 20 ms.
    for (0..2) |u| {
        for (0..50) |_| try s.consume(&quiet, false);
        for (0..@as(usize, if (u == 0) 75 else 50)) |_| try s.consume(&tone, false);
        for (0..50) |_| try s.consume(&quiet, false);
    }
    var ends: usize = 0;
    var partials: usize = 0;
    for (s.out.items) |r| switch (r.kind) {
        .final => return error.EarlyFinal,
        .partial => partials += 1,
        .end => {
            ends += 1;
            // The end of the voice: 2.5 s and 5.5 s into the stream.
            const voiced: f64 = if (ends == 1) 2.5 else 5.5;
            try std.testing.expectApproxEqAbs(voiced, r.end, 0.05);
            try std.testing.expect(r.text.len > 0);
        },
    };
    try std.testing.expectEqual(@as(usize, 2), ends);
    try std.testing.expect(partials > 0);
    // The end is the last result of each utterance.
    try std.testing.expectEqual(Kind.end, s.out.items[s.out.items.len - 1].kind);
}
