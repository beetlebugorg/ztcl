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
//!    When a pass takes over half a step and the model can time words,
//!    the next pass reads only the audio from the second last stable word
//!    on (`trim`), and the words before it stay. So the time of a pass
//!    follows the new audio, and the live text goes on in a long utterance
//!    with no pause (ztcl#2629). Before two passes agree, a pass that is
//!    too slow waits for as much new audio as it takes time.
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
//!    no voice, when the last pass, scaled to the length, takes less than
//!    `step_ms`, the worker decodes the utterance up to
//!    that frame, the same audio as the endpoint. When the silence reaches `silence_ms`
//!    and no voice came in the meantime, the endpoint uses that text and
//!    makes no pass. A frame with voice drops the early text. After the
//!    voice stops, no partial pass starts, so a partial pass does not
//!    delay the early pass, and one that runs ends after 100 ms of silence
//!    (`silent`). On a fast machine, the latency from the end
//!    of the voice to the final text is then `silence_ms`. On a slow
//!    machine it is 200 ms and one pass, or `silence_ms` and one pass.
//!    Each pass gives its tokens to the next one as a draft
//!    (`speech.Options.draft`), so the decoder has little to do.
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
    /// The count of the words of `prev` that are stable.
    stable: usize = 0,
    /// The partial passes read utt[base..]. The stable words before it are
    /// in `fixed`, and `prev` has the words after it (`trim`).
    base: usize = 0,
    fixed: std.ArrayList([]u8) = .empty,
    /// The samples and the time of the last pass.
    last_n: usize = 0,
    last_ns: u64 = 0,
    /// The most new audio in ns that a pass waits for. It doubles after each
    /// pass that takes longer than its audio: a computer that is always too slow
    /// then does little work before the pass of the endpoint.
    patience_ns: f64 = first_patience_ns,
    /// The tokens of the last pass: the draft of the next one, whose audio is
    /// nearly the same.
    tokens: std.ArrayList(u32) = .empty,
    /// The words of the early pass of the endpoint, over utt[0..early_n].
    /// `early_n` is 0 when there is no early pass.
    early: std.ArrayList([]u8) = .empty,
    early_n: usize = 0,
    /// True while a partial pass runs that a silence can end (`silent`),
    /// and after a pass that one ended.
    cuts: bool = false,
    cut: bool = false,
    /// The decoder of the tests: the text of the samples [from, n) of the
    /// utterance, in place of the model, and the time of a pass for each
    /// sample in ns. Each word of it takes 200 ms.
    fake: ?*const fn (from: usize, n: usize) []const u8 = null,
    fake_ns: u64 = 0,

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
        s.fixed.deinit(s.gpa);
        s.dropEarly();
        s.early.deinit(s.gpa);
        s.tokens.deinit(s.gpa);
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
        if (s.talking and s.quiet < tail and s.due()) try s.pass();
    }

    /// True when the frame `f` has voice. The floor of the noise follows a
    /// frame that has none.
    fn hears(noise: *f32, f: *const [frame]f32) bool {
        var e: f32 = 0;
        var flips: u32 = 0;
        for (f, 0..) |v, j| {
            e += v * v;
            if (j > 0 and (v >= 0) != (f[j - 1] >= 0)) flips += 1;
        }
        const rms = @sqrt(e / frame);
        const zcr = @as(f32, @floatFromInt(flips)) / frame;
        const voice = (rms > 3 * noise.* and rms > 0.01) or (rms > 2 * noise.* and rms > 0.005 and zcr > 0.5);
        if (!voice) noise.* = 0.95 * noise.* + 0.05 * @max(rms, 0.0005);
        return voice;
    }

    /// True when the voice stopped while a partial pass runs: the last
    /// 100 ms that wait for the worker have none. The pass of the endpoint
    /// then starts sooner, as the partial pass ends (`speech.Options.stop`).
    /// Only a pass that takes less than a step ends so, and never two of
    /// them in a row: else a breath now and then ends each pass of a slow
    /// machine, and no words come before the endpoint.
    fn silent(ctx: ?*anyopaque) bool {
        const s: *Stream = @ptrCast(@alignCast(ctx.?));
        s.lock.lock();
        defer s.lock.unlock();
        if (s.stop) return true;
        if (!s.cuts) return false;
        const x = s.inbox.items;
        if (x.len < 5 * frame) return false;
        var noise = s.noise;
        for (0..5) |i| if (hears(&noise, x[x.len - (i + 1) * frame ..][0..frame])) return false;
        return true;
    }

    fn onFrame(s: *Stream, f: *const [frame]f32) !void {
        const voice = hears(&s.noise, f);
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

    /// The time in ns of a pass over `n` samples, from the last pass.
    fn cost(s: *const Stream, n: usize) f64 {
        if (s.last_n == 0) return 0;
        return @as(f64, @floatFromInt(s.last_ns)) * @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(s.last_n));
    }

    /// True when a pass over `n` samples can end within 2 steps, from
    /// the time of the last pass. A slow model or a busy machine then
    /// makes no partial pass, and the pass of the endpoint starts sooner.
    fn cheap(s: *const Stream, n: usize) bool {
        return s.last_n == 0 or s.cost(n) < 2e6 * @as(f64, @floatFromInt(s.cfg.step_ms));
    }

    /// True when it is time for a partial pass: after a step of new audio,
    /// when the pass is cheap. A pass that is not cheap waits for as much
    /// new audio as it takes time, when `trim` can make the next ones
    /// short: two passes must agree before that. The first pass of a model
    /// can be slow only because its weights come from the disk, so the wait
    /// has an end (`patience_ns`), and the next pass measures the time again.
    fn due(s: *const Stream) bool {
        const new = s.utt.items.len - s.passed;
        if (new < s.cfg.step_ms * (rate / 1000)) return false;
        const n = s.utt.items.len - s.base;
        return s.cheap(n) or (s.canTrim() and @as(f64, @floatFromInt(new)) * (1e9 / @as(f64, rate)) >= @min(s.cost(n), s.patience_ns));
    }

    const first_patience_ns: f64 = 3e9;

    /// True when the model can time words.
    fn canTrim(s: *const Stream) bool {
        return s.fake != null or (s.cfg.opts.fold != null and s.model.canTimeWords());
    }

    /// True when a pass over `n` samples takes over half a step: then the
    /// next passes read less audio (`trim`).
    fn slow(s: *const Stream, n: usize) bool {
        return s.cost(n) > 0.5e6 * @as(f64, @floatFromInt(s.cfg.step_ms));
    }

    /// True when a pass over `n` samples takes less than a step, from the
    /// time of the last pass. The early pass runs only then, so a slow model
    /// or a busy machine does not lose a full pass at each short pause. A
    /// pass that ends after `silence_ms` still gives the final text sooner
    /// than one that starts there.
    fn quick(s: *const Stream, n: usize) bool {
        if (s.last_n == 0) return false;
        return s.cost(n) < 1e6 * @as(f64, @floatFromInt(s.cfg.step_ms));
    }

    fn secs(n: u64) f64 {
        return @as(f64, @floatFromInt(n)) / rate;
    }

    /// The words of one pass over utt[from..n]. `starts` gets the start of
    /// each word in samples of the utterance, or `no_time` when the model
    /// does not say it.
    fn decode(s: *Stream, from: usize, n: usize, words: *std.ArrayList([]u8), starts: ?*std.ArrayList(usize)) !void {
        if (s.fake) |f| {
            if (s.cfg.opts.stop) |stop| if (stop(s.cfg.opts.stop_ctx)) return error.Stopped;
            var it = std.mem.tokenizeAny(u8, f(from, n), " ");
            while (it.next()) |w| {
                if (starts) |t| try t.append(s.gpa, from + words.items.len * (rate / 5));
                try words.append(s.gpa, try s.gpa.dupe(u8, w));
            }
            s.last_n = n - from;
            s.last_ns = @max(1, s.fake_ns * (n - from));
            s.passes += 1;
            return;
        }
        var o = s.cfg.opts;
        o.words = starts != null and s.canTrim();
        o.draft = &s.tokens;
        const t0 = thread.nowNs();
        const segs = try s.model.transcribe(s.gpa, s.utt.items[from..n], o);
        defer speech.freeSegments(s.gpa, segs);
        const dt: u64 = @intCast(@max(0, thread.nowNs() - t0));
        s.last_n = n - from;
        s.last_ns = dt;
        s.lock.lock();
        s.passes += 1;
        s.pass_ns = dt;
        s.lock.unlock();
        for (segs) |sg| {
            var it = std.mem.tokenizeAny(u8, sg.text, " \t\n");
            // A word of punctuation only has no time, so `sg.words` can have
            // fewer words than the text.
            var at: usize = 0;
            while (it.next()) |w| {
                if (starts) |t| {
                    const known = at < sg.words.len and std.mem.eql(u8, sg.words[at].text, w);
                    try t.append(s.gpa, if (known) from + @as(usize, @intFromFloat(@max(0, sg.words[at].start) * rate)) else no_time);
                    at += @intFromBool(known);
                }
                try words.append(s.gpa, try s.gpa.dupe(u8, w));
            }
        }
    }

    /// The count of the words at the start of `words` that are the words
    /// `known`: the split with the least edits. Two passes over different
    /// audio can write a word in two ways, or as two words. Only a word that
    /// looks like the known one takes its place for one edit. Another word is
    /// one that is gone and one that is new, so it stays in the text.
    fn split(gpa: std.mem.Allocator, known: []const []u8, words: []const []u8) !usize {
        const row = try gpa.alloc(usize, words.len + 1);
        defer gpa.free(row);
        for (row, 0..) |*v, j| v.* = j;
        for (known, 1..) |k, i| {
            var diag = row[0];
            row[0] = i;
            for (words, 1..) |w, j| {
                const sub = diag + @as(usize, if (same(k, w)) 0 else if (alike(k, w)) 1 else 2);
                diag = row[j];
                row[j] = @min(sub, @min(row[j], row[j - 1]) + 1);
            }
        }
        var best: usize = 0;
        for (row, 0..) |v, j| {
            const far = @max(j, known.len) - @min(j, known.len);
            const best_far = @max(best, known.len) - @min(best, known.len);
            if (v < row[best] or (v == row[best] and far < best_far)) best = j;
        }
        return best;
    }

    /// True when at most half of the letters differ, such as "folder" and
    /// "boulder", or when one word is the start of the other.
    fn alike(a: []const u8, b: []const u8) bool {
        const long = @max(a.len, b.len);
        if (a.len == 0 or b.len == 0) return false;
        if (std.ascii.startsWithIgnoreCase(a, b) or std.ascii.startsWithIgnoreCase(b, a)) return true;
        var row: [32]usize = undefined;
        if (b.len >= row.len) return false;
        for (row[0 .. b.len + 1], 0..) |*v, j| v.* = j;
        for (a, 1..) |x, i| {
            var diag = row[0];
            row[0] = i;
            for (b, 1..) |y, j| {
                const sub = diag + @intFromBool(std.ascii.toLower(x) != std.ascii.toLower(y));
                diag = row[j];
                row[j] = @min(sub, @min(row[j], row[j - 1]) + 1);
            }
        }
        return 2 * row[b.len] <= long;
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
        defer freeWords(s.gpa, &words);
        var starts: std.ArrayList(usize) = .empty;
        defer starts.deinit(s.gpa);
        const timed = s.base > 0 or s.slow(n - s.base);
        const again = s.last_n > 0;
        s.cfg.opts.stop = silent;
        s.cfg.opts.stop_ctx = s;
        defer s.cfg.opts.stop = null;
        s.cuts = !s.cut and s.quick(n - s.base);
        s.cut = false;
        s.decode(s.base, n, &words, if (timed) &starts else null) catch |e| {
            s.cut = true;
            return if (e == error.Stopped) {} else e;
        };
        if (s.cost(rate) < 1e9) s.patience_ns = first_patience_ns else if (again) s.patience_ns *= 2;
        if (s.base > 0) {
            // The audio starts inside the text, so its first words can be
            // wrong. The stable words of the passes before stay.
            const at = try split(s.gpa, s.prev.items[0..s.stable], words.items);
            for (words.items[0..at]) |w| s.gpa.free(w);
            words.replaceRangeAssumeCapacity(0, at, &.{});
            starts.replaceRangeAssumeCapacity(0, at, &.{});
            try words.ensureUnusedCapacity(s.gpa, s.stable);
            try starts.ensureUnusedCapacity(s.gpa, s.stable);
            for (s.prev.items[0..s.stable], 0..) |w, i| {
                const copy = try s.gpa.dupe(u8, w);
                words.insertAssumeCapacity(i, copy);
                starts.insertAssumeCapacity(i, no_time);
            }
        }
        var agree: usize = 0;
        while (agree < words.items.len and agree < s.prev.items.len and same(words.items[agree], s.prev.items[agree])) agree += 1;
        if (agree > s.stable) {
            if (!s.cfg.whole) try s.post(.final, words.items[s.stable..agree], n);
            s.stable = agree;
        }
        if (s.cfg.whole) {
            var all: std.ArrayList([]u8) = .empty;
            defer all.deinit(s.gpa);
            try all.appendSlice(s.gpa, s.fixed.items);
            try all.appendSlice(s.gpa, words.items);
            if (all.items.len > 0) try s.post(.partial, all.items, n);
        } else if (s.stable < words.items.len) try s.post(.partial, words.items[s.stable..], n);
        std.mem.swap(std.ArrayList([]u8), &s.prev, &words);
        if (s.slow(n - s.base)) try s.trim(starts.items);
    }

    /// A word whose start is not known.
    const no_time = std.math.maxInt(usize);
    /// The stable words that the next pass reads again.
    const overlap = 2;

    /// Lets the next pass start at the last stable words, so that its time
    /// follows the new audio and not the length of the utterance. `starts`
    /// are the starts of the words of `prev`.
    fn trim(s: *Stream, starts: []const usize) !void {
        if (starts.len == 0 or s.stable <= overlap) return;
        var k = s.stable - overlap;
        while (k > 0 and starts[k] == no_time) k -= 1;
        if (k == 0 or starts[k] <= s.base or starts[k] >= s.utt.items.len) return;
        try s.fixed.appendSlice(s.gpa, s.prev.items[0..k]);
        s.prev.replaceRangeAssumeCapacity(0, k, &.{});
        s.stable -= k;
        s.base = starts[k];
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
        if (n >= rate / 10) try s.decode(0, n, &s.early, null);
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
        defer freeWords(s.gpa, &words);
        if (s.early_n == @max(n, 1)) {
            std.mem.swap(std.ArrayList([]u8), &words, &s.early);
        } else if (n >= rate / 10) try s.decode(0, n, &words, null);
        s.dropEarly();
        // The words that are out already. With no trim it is their count.
        var at: usize = if (s.cfg.whole) 0 else s.stable;
        if (!s.cfg.whole and s.base > 0) {
            try s.fixed.appendSlice(s.gpa, s.prev.items[0..s.stable]);
            s.prev.replaceRangeAssumeCapacity(0, s.stable, &.{});
            at = try split(s.gpa, s.fixed.items, words.items);
        }
        if (at < words.items.len) try s.post(if (s.cfg.whole) .end else .final, words.items[at..], @min(n, s.voiced_end));
        s.dropWords();
        s.tokens.clearRetainingCapacity();
        s.stable = 0;
        s.base = 0;
        s.talking = false;
        s.passed = 0;
        s.cut = false;
    }

    fn dropWords(s: *Stream) void {
        for (s.prev.items) |w| s.gpa.free(w);
        s.prev.clearRetainingCapacity();
        for (s.fixed.items) |w| s.gpa.free(w);
        s.fixed.clearRetainingCapacity();
    }

    fn freeWords(gpa: std.mem.Allocator, list: *std.ArrayList([]u8)) void {
        for (list.items) |w| gpa.free(w);
        list.deinit(gpa);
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
    // A pass of 1 s took 40 ms: 2 s take 80 ms, within a step of 600 ms.
    s.last_n = rate;
    s.last_ns = 40 * std.time.ns_per_ms;
    try std.testing.expect(s.quick(2 * rate));
    // A pass of 1 s took 400 ms: 2 s take 800 ms, past a step.
    s.last_ns = 400 * std.time.ns_per_ms;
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
fn fakeWords(_: usize, n: usize) []const u8 {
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

/// 125 words with one of 200 ms each, for 25 s of speech.
const long_text = blk: {
    @setEvalBranchQuota(200_000);
    var t: []const u8 = "";
    for (0..125) |i| t = t ++ std.fmt.comptimePrint("w{d:0>3} ", .{i});
    break :blk t;
};
var longest: usize = 0;

fn fakeLong(from: usize, n: usize) []const u8 {
    longest = @max(longest, n - from);
    const a: usize = @min(from / (rate / 5), 125);
    const b: usize = @min(n / (rate / 5), 125);
    return long_text[5 * a .. 5 * b];
}

test "stream: a slow machine keeps the live text in an utterance with no pause" {
    const gpa = std.testing.allocator;
    // A pass takes 0.33 s for each second of audio, as on a Raspberry Pi 5,
    // and 1.4 s, where no way keeps up: then few passes come, and each word
    // is there at the end.
    for ([_]struct { bool, u64, usize, f64 }{ .{ true, 330, 4 * rate, 1.0 }, .{ false, 330, 4 * rate, 1.0 }, .{ true, 1400, 10 * rate, 11.0 }, .{ false, 1400, 10 * rate, 11.0 } }) |c| {
        const whole, const ms, const most, const gap = c;
        var s: Stream = .{ .gpa = gpa, .model = undefined, .cfg = .{ .whole = whole }, .fake = fakeLong, .fake_ns = ms * std.time.ns_per_ms / rate };
        defer {
            for (s.out.items) |r| gpa.free(r.text);
            s.out.deinit(gpa);
            s.utt.deinit(gpa);
            s.dropWords();
            s.prev.deinit(gpa);
            s.fixed.deinit(gpa);
            s.dropEarly();
            s.early.deinit(gpa);
        }
        longest = 0;
        var tone: [frame]f32 = undefined;
        for (&tone, 0..) |*v, j| v.* = 0.2 * @sin(@as(f32, @floatFromInt(j)) * 0.3);
        // 20 s of voice with no pause.
        for (0..1000) |_| try s.consume(&tone, false);
        try std.testing.expect(longest < most);
        var last: f64 = 0;
        for (s.out.items) |r| {
            try std.testing.expect(r.end - last < gap);
            last = r.end;
        }
        try std.testing.expect(last > 20 - gap);
        const quiet: [frame]f32 = @splat(0);
        for (0..50) |_| try s.consume(&quiet, false);
        // Each word comes one time, in its order.
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        for (s.out.items) |r| if (r.kind != .partial) {
            try text.appendSlice(gpa, r.text);
            try text.append(gpa, ' ');
        };
        try std.testing.expectEqualStrings(long_text[0..text.items.len], text.items);
        try std.testing.expect(text.items.len >= 5 * 99);
    }
}

test "stream: a breath in each pass does not end the live text" {
    const gpa = std.testing.allocator;
    // A pass over 1 s of audio takes 330 ms (slow after 2 s) and 20 ms.
    for ([_]u64{ 330, 20 }) |ms| {
        var s: Stream = .{ .gpa = gpa, .model = undefined, .cfg = .{ .whole = true }, .fake = fakeLong, .fake_ns = ms * std.time.ns_per_ms / rate };
        defer {
            for (s.out.items) |r| gpa.free(r.text);
            s.out.deinit(gpa);
            s.utt.deinit(gpa);
            s.inbox.deinit(gpa);
            s.dropWords();
            s.prev.deinit(gpa);
            s.fixed.deinit(gpa);
            s.dropEarly();
            s.early.deinit(gpa);
        }
        // 100 ms of silence wait for the worker in each pass.
        try s.inbox.appendNTimes(gpa, 0, 5 * frame);
        longest = 0;
        var tone: [frame]f32 = undefined;
        for (&tone, 0..) |*v, j| v.* = 0.2 * @sin(@as(f32, @floatFromInt(j)) * 0.3);
        for (0..1000) |_| try s.consume(&tone, false);
        var last: f64 = 0;
        for (s.out.items) |r| {
            try std.testing.expect(r.end - last < 2);
            last = r.end;
        }
        try std.testing.expect(last > 18);
        if (ms == 330) try std.testing.expect(longest < 4 * rate);
    }
}

test "stream: a first pass that is slow does not end the live text" {
    const gpa = std.testing.allocator;
    var s: Stream = .{ .gpa = gpa, .model = undefined, .cfg = .{ .whole = true }, .fake = fakeLong, .fake_ns = 5 * std.time.ns_per_s / rate };
    defer {
        for (s.out.items) |r| gpa.free(r.text);
        s.out.deinit(gpa);
        s.utt.deinit(gpa);
        s.dropWords();
        s.prev.deinit(gpa);
        s.fixed.deinit(gpa);
        s.dropEarly();
        s.early.deinit(gpa);
    }
    var tone: [frame]f32 = undefined;
    for (&tone, 0..) |*v, j| v.* = 0.2 * @sin(@as(f32, @floatFromInt(j)) * 0.3);
    for (0..1000) |_| {
        try s.consume(&tone, false);
        // The weights are in memory after the first pass.
        if (s.passes == 1) s.fake_ns = 200 * std.time.ns_per_ms / rate;
    }
    try std.testing.expect(s.out.items.len > 10);
    try std.testing.expect(s.out.items[1].end < 4);
    try std.testing.expect(s.out.items[s.out.items.len - 1].end > 19);
}

test "stream: the split of a text after known words" {
    const gpa = std.testing.allocator;
    const Case = struct { []const u8, []const u8, usize };
    for ([_]Case{
        .{ "the red folder", "The red boulder is here", 3 },
        .{ "the red folder", "the red is here", 2 },
        .{ "ice cream", "icecream is good", 1 },
        .{ "we go to the", "we go to the harbor", 4 },
        .{ "we go two", "we go to the harbor", 3 },
        .{ "", "a b", 0 },
        .{ "a b", "", 0 },
    }) |c| {
        var lists: [2]std.ArrayList([]u8) = .{ .empty, .empty };
        defer for (&lists) |*l| Stream.freeWords(gpa, l);
        for ([_][]const u8{ c[0], c[1] }, &lists) |text, *l| {
            var it = std.mem.tokenizeAny(u8, text, " ");
            while (it.next()) |w| try l.append(gpa, try gpa.dupe(u8, w));
        }
        try std.testing.expectEqual(c[2], try Stream.split(gpa, lists[0].items, lists[1].items));
    }
}
