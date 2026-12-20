//! The mixer of the audio engine (docs/dev/audio-engine.md): the voices,
//! their clock of frames, and the rings between the thread of the
//! interpreter and the thread of the audio.
//!
//! `render` fills a buffer of interleaved stereo f32 frames. It runs on
//! the audio thread of the host, or on the thread of the interpreter for
//! `ztcl::audio render`; it allocates no memory, waits on no lock, and
//! makes no system call. The interpreter thread talks to it through
//! three rings with one writer and one reader each (`Ring`):
//!
//! - `cmds`, from the interpreter: start, stop, and change a voice, and
//!   free a sound. `render` reads each command at the start of a buffer.
//! - `events`, to the interpreter: the end of each voice, with its frame.
//!   With a full ring the engine drops the new event and counts it.
//! - `freed`, to the interpreter: a sound that no voice plays any more,
//!   for the interpreter to free. So the audio thread frees no memory.
//! - `beats`, to the interpreter: the first step of each beat of a
//!   pattern. `retired`: the tracks of a pattern after a swap or the end
//!   of the pattern, for the interpreter to free.
//!
//! The clock is `frame`, the count of frames that `render` gave since
//! the start. A voice starts at its frame `at`, also in the middle of a
//! buffer; a voice with `at` in the past starts at once. A stop fades the
//! voice out over `fade` frames, so a stop gives no click. The math is
//! f32 in a fixed order with strict floating point, so each platform
//! gives the same samples.
//!
//! The sequencer plays the patterns (`Seq`). Each pattern has a tempo
//! map (`tempo.zig`) and the grid tick of its next step. At the start of
//! a buffer, after the commands, each pattern plays each step whose grid
//! frame is before the end of the buffer, in order. At a step it first
//! applies what waits for that step: at the first step of a bar the
//! options of `configure` and the end of `-loop`; the tempo changes of
//! that bar; and new tracks. Then it starts a voice for each hit, at the
//! frame of the tick of the step plus the swing and the offset of the
//! hit, and posts a beat at the first step of a beat. A count-in bar
//! plays the sound of the first track on each beat. A muted bar of
//! `-gap` plays no hit and posts its beats. All the math of time is in
//! integers, so the frames are the same on each platform.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const tempo = @import("tempo.zig");

/// A sound in memory: interleaved stereo f32 frames at the rate of the
/// engine, from `sound.zig`.
pub const Sound = struct {
    pcm: []f32,
    gain: f32 = 1,
    /// The velocity layers of `load -layers`, by their highest gain, low
    /// to high. A sound with layers has no `pcm` of its own.
    layers: []Layer = &.{},

    /// The frames of the sound: of its longest recording when it has layers.
    pub fn frames(s: *const Sound) u64 {
        var n: u64 = s.pcm.len / 2;
        for (s.layers) |l| for (l.takes) |t| {
            n = @max(n, t.len / 2);
        };
        return n;
    }

    /// The frames that a hit of `gain` plays. With layers: the first layer
    /// whose top is at or above the gain (the last one above every top),
    /// and the recordings of that layer in turn. Only the audio thread
    /// calls it, so the turn needs no atomic.
    pub fn pick(s: *Sound, gain: f32) []const f32 {
        if (s.layers.len == 0) return s.pcm;
        var l = &s.layers[s.layers.len - 1];
        for (s.layers) |*x| if (gain <= x.top) {
            l = x;
            break;
        };
        const t = l.takes[l.next];
        l.next = if (l.next + 1 >= l.takes.len) 0 else l.next + 1;
        return t;
    }
};

/// One velocity layer: its highest gain, and its recordings of one hit.
pub const Layer = struct {
    top: f32,
    takes: [][]f32,
    /// The recording of the next hit.
    next: u32 = 0,
};

pub const max_voices = 64;
/// The plays with a start frame that wait for it (`play -in`, `-at`).
pub const max_scheduled = 16384;
/// The plays that can wait before `configure -schedule` (ztcl#2544).
pub const default_scheduled = 256;
/// The frames of the fade of a stop.
pub const fade = 64;

pub const max_patterns = 16;
pub const max_tracks = 64;
pub const max_steps = 256;
/// The tempo changes of a pattern that wait.
pub const max_waiting = 8;

/// When a tempo change applies: at once, at the first step of a bar, at
/// the first tick at or after a frame, or at the next bar.
pub const When = union(enum) { now, bar: i64, frame: u64, next_bar };

pub const Cmd = union(enum) {
    play: struct { id: u32, sound: *Sound, at: u64, gain: f32, pan: f32, choke: u16, loops: u32 = 1 },
    stop: struct { id: u32, at: u64 },
    set: struct { id: u32, gain: f32, pan: f32 },
    /// Stop each voice of the sound now, and give it back on `freed`.
    free: *Sound,
    pattern: struct { slot: u8, id: u32, tracks: *Tracks, opts: Opts, at: u64 },
    pattern_stop: struct { slot: u8, id: u32, at: u64 },
    /// New tracks of the same cycle, from the next step.
    pattern_tracks: struct { slot: u8, id: u32, tracks: *Tracks },
    /// New options, from the next bar.
    pattern_opts: struct { slot: u8, id: u32, opts: Opts },
    tempo: struct { slot: u8, id: u32, milli: u32, when: When },
    /// A new buffer of the schedule, with room for each play that waits.
    /// The plays move to it, and the old buffer goes back on
    /// `old_schedules` (ztcl#2544).
    schedule: []Waiting,
};

/// The end of a voice or of a pattern.
pub const Event = struct { id: u32, frame: u64, stopped: bool };

/// The first step of a beat of a pattern. `bar` is 0 or less in a
/// count-in, and `step` is the step in the bar, from 1.
pub const Beat = struct { id: u32, bar: i32, beat: u16, step: u16, accent: bool, muted: bool, frame: u64 };

pub const StepKind = enum(u8) { rest, accent, hit, gain };

/// A step of a track: `X` (accent), `x` (hit, at the gain `-accent`),
/// `.` (rest), or a gain. `offset` moves the hit later, in ticks.
pub const Step = struct { kind: StepKind = .rest, gain: f32 = 0, offset: u16 = 0 };

pub const Track = struct {
    /// Null after `unload` of its sound.
    sound: ?*Sound,
    gain: f32 = 1,
    pan: f32 = 0,
    choke: u16 = 0,
    steps: []Step,
};

/// The tracks of a pattern, built on the interpreter thread. The engine
/// owns them from the command that gives them, and gives them back on
/// `retired`.
pub const Tracks = struct {
    tracks: []Track,
    /// The steps of the longest track.
    longest: u32,
    /// The memory of the steps of each track.
    all: []Step = &.{},

    /// The steps of one cycle: the longest track, and one bar at least.
    pub fn cycle(t: *const Tracks, bar_steps: u32) u32 {
        return @max(t.longest, bar_steps);
    }
};

/// The options of a pattern. The math uses integers only.
pub const Opts = struct {
    /// The tempo at the start, in thousandths of a BPM.
    milli: u32 = 120_000,
    beats: u8 = 4,
    note: u8 = 4,
    sub: u8 = 1,
    /// The swing in millionths of a step.
    swing: u32 = 0,
    accent: f32 = 0.6,
    loop: u32 = 0,
    play: u32 = 0,
    mute: u32 = 0,
    countin: u8 = 0,

    /// The ticks of a beat.
    pub fn tpb(o: Opts) u32 {
        return 4 * tempo.ticks_per_quarter / @as(u32, o.note);
    }
    pub fn stepTicks(o: Opts) u32 {
        return o.tpb() / o.sub;
    }
    pub fn barSteps(o: Opts) u32 {
        return @as(u32, o.beats) * o.sub;
    }
    /// The delay of each second step, rounded to a whole tick.
    pub fn swingTicks(o: Opts) u32 {
        return @intCast((@as(u64, o.swing) * o.stepTicks() + 500_000) / 1_000_000);
    }
    /// True when bar `bar` (from 1) is a muted bar of `-gap`.
    pub fn muted(o: Opts, bar: i64) bool {
        if (o.mute == 0 or bar < 1) return false;
        return @mod(bar - 1, @as(i64, o.play) + o.mute) >= o.play;
    }
};

/// The position of a pattern in one word, for the interpreter thread:
/// the bar in the high 32 bits, then `muted`, the beat, and the step.
pub const Position = struct {
    bar: i32,
    beat: u16,
    step: u16,
    muted: bool,

    pub fn pack(p: Position) u64 {
        const b: u32 = @bitCast(p.bar);
        return @as(u64, b) << 32 | @as(u64, @intFromBool(p.muted)) << 31 | @as(u64, p.beat) << 16 | p.step;
    }
    pub fn unpack(w: u64) Position {
        return .{ .bar = @bitCast(@as(u32, @truncate(w >> 32))), .muted = (w >> 31) & 1 == 1, .beat = @truncate((w >> 16) & 0x7fff), .step = @truncate(w) };
    }
};

/// A word of 64 bits from the audio thread to the interpreter thread,
/// as two words of 32 bits under a sequence counter, so a target with
/// atomics of 32 bits only (wasm32) has it too. The writer never waits;
/// the reader reads again while a write is in progress.
pub const Published = struct {
    seq: std.atomic.Value(u32) = .init(0),
    lo: std.atomic.Value(u32) = .init(0),
    hi: std.atomic.Value(u32) = .init(0),

    pub fn store(p: *Published, w: u64) void {
        _ = p.seq.fetchAdd(1, .acq_rel);
        p.lo.store(@truncate(w), .release);
        p.hi.store(@truncate(w >> 32), .release);
        _ = p.seq.fetchAdd(1, .acq_rel);
    }

    pub fn load(p: *Published) u64 {
        while (true) {
            const a = p.seq.load(.acquire);
            const lo = p.lo.load(.acquire);
            const hi = p.hi.load(.acquire);
            if (a % 2 == 0 and p.seq.load(.acquire) == a) return @as(u64, hi) << 32 | lo;
        }
    }
};

const BarTempo = struct { bar: i64, milli: u32 };

/// A pattern that plays.
pub const Seq = struct {
    id: u32,
    tracks: *Tracks,
    next_tracks: ?*Tracks = null,
    opts: Opts,
    next_opts: ?Opts = null,
    map: tempo.Map,
    /// The grid tick, the bar, the step in the bar, and the step in the
    /// cycle of the next step.
    tick: u64 = 0,
    bar: i64,
    step: u32 = 0,
    cycle: u32 = 0,
    stop_at: ?u64 = null,
    bar_tempos: [max_waiting]?BarTempo = @splat(null),
    /// For the interpreter thread: the position of the last step, the
    /// tempo there, and the count of tempo changes that wait.
    now: Published = .{},
    tempo_now: std.atomic.Value(u32),
    waiting: std.atomic.Value(u32) = .init(0),

    fn publish(q: *Seq) void {
        var w = q.map.waiting(q.tick);
        for (q.bar_tempos) |b| w += @intFromBool(b != null);
        q.waiting.store(w, .release);
    }
};

/// A ring of `n` slots with one writer and one reader, on two threads.
pub fn Ring(comptime T: type, comptime n: u32) type {
    return struct {
        const Self = @This();
        items: [n]T = undefined,
        head: std.atomic.Value(u32) = .init(0),
        tail: std.atomic.Value(u32) = .init(0),

        /// The writer: false when the ring is full.
        pub fn push(r: *Self, x: T) bool {
            const t = r.tail.load(.monotonic);
            if (t -% r.head.load(.acquire) == n) return false;
            r.items[t % n] = x;
            r.tail.store(t +% 1, .release);
            return true;
        }

        /// The free slots, for the writer.
        pub fn room(r: *Self) u32 {
            return n - (r.tail.load(.monotonic) -% r.head.load(.acquire));
        }

        /// The reader.
        pub fn pop(r: *Self) ?T {
            const h = r.head.load(.monotonic);
            if (h == r.tail.load(.acquire)) return null;
            const x = r.items[h % n];
            r.head.store(h +% 1, .release);
            return x;
        }
    };
}

/// A play that waits for its start frame.
pub const Waiting = struct {
    id: u32,
    sound: *Sound,
    at: u64,
    order: u64,
    gain: f32,
    pan: f32,
    choke: u16,
    loops: u32,
    stop_at: ?u64 = null,

    fn before(a: Waiting, b: Waiting) bool {
        return a.at < b.at or (a.at == b.at and a.order < b.order);
    }
};

const Voice = struct {
    id: u32,
    sound: *Sound,
    /// The frames that the voice plays: the sound, or one recording of
    /// a layer of it.
    pcm: []const f32,
    /// The frame of the engine of the first frame of the sound.
    at: u64,
    /// The next frame of the sound.
    pos: u64 = 0,
    gain: f32,
    pan: f32,
    choke: u16,
    /// The plays of the sound that are left, this one included, or 0 to
    /// play it again until a stop (`play FILE -loop`).
    loops: u32 = 1,
    /// The frame of the engine where the fade of a stop starts, or null.
    stop_at: ?u64 = null,
    /// The frames of the fade that are left, once it started.
    fading: u32 = fade,
};

/// The id of the voices of a pattern: they post no end.
const quiet = 0;

pub const Engine = struct {
    rate: u32,
    frame: u64 = 0,
    voices: [max_voices]?Voice = @splat(null),
    cmds: Ring(Cmd, 1024) = .{},
    events: Ring(Event, 256) = .{},
    freed: Ring(*Sound, 256) = .{},
    beats: Ring(Beat, 256) = .{},
    retired: Ring(*Tracks, 2048) = .{},
    seqs: [max_patterns]?Seq = @splat(null),
    /// The events that a full ring dropped.
    dropped: u32 = 0,
    /// The plays that wait for their start frame: a heap of the earliest
    /// start, then of the first command. A note takes a voice only at its
    /// start, so a steal never takes a note that has yet to sound.
    /// The interpreter makes the buffer at the first play and sizes it
    /// with `configure -schedule`, outside the thread of the audio, so it
    /// counts in the memory limit and an engine with no play holds none.
    waiting: []Waiting = &.{},
    old_schedules: Ring([]Waiting, 8) = .{},
    nwaiting: u32 = 0,
    /// The count of the commands of the order of plays.
    order: u64 = 0,
    /// The plays that the interpreter sent and that have no voice yet. The
    /// interpreter adds 1 before it sends a play, and refuses a play at
    /// `max_scheduled`, so the heap has room for each play.
    scheduled: std.atomic.Value(u32) = .init(0),
    /// The voices that the engine may use, 1 to `max_voices`
    /// (`configure -voices`).
    nvoices: std.atomic.Value(u32) = .init(max_voices),
    /// The voices that played in the last buffer, for `info`.
    playing: std.atomic.Value(u32) = .init(0),

    pub fn init(rate: u32) Engine {
        return .{ .rate = rate };
    }

    /// The count of voices that play or wait.
    pub fn live(e: *const Engine) u32 {
        var n: u32 = 0;
        for (e.voices) |v| n += @intFromBool(v != null);
        return n;
    }

    /// Fills `out`, interleaved stereo, and moves the clock.
    pub fn render(e: *Engine, out: []f32) void {
        @setFloatMode(.strict);
        while (e.cmds.pop()) |c| e.apply(c);
        @memset(out, 0);
        const n: u64 = out.len / 2;
        for (&e.seqs) |*slot| if (slot.* != null) e.advance(slot, e.frame + n);
        while (e.nwaiting > 0 and e.waiting[0].at < e.frame + n) {
            const w = e.popWaiting();
            const v = e.startVoice(w.id, w.sound, w.at, w.gain, w.gain, w.pan, w.choke);
            v.loops = w.loops;
            v.stop_at = w.stop_at;
            _ = e.scheduled.fetchSub(1, .release);
        }
        for (&e.voices) |*slot| {
            if (slot.*) |*v| {
                if (e.mix(v, out, n)) |ev| {
                    e.post(ev);
                    slot.* = null;
                }
            }
        }
        e.frame += n;
        e.playing.store(e.live(), .release);
    }

    /// The count of patterns that play or wait.
    pub fn patterns(e: *const Engine) u32 {
        var n: u32 = 0;
        for (e.seqs) |q| n += @intFromBool(q != null);
        return n;
    }

    fn post(e: *Engine, ev: Event) void {
        if (ev.id == quiet) return;
        if (!e.events.push(ev)) e.dropped +|= 1;
    }

    /// `vel` is the velocity of the hit, 0 to 1: the gain of the step or of
    /// `play`, before the gain of the track. It picks the layer.
    fn startVoice(e: *Engine, id: u32, snd: *Sound, at: u64, vel: f32, gain: f32, pan: f32, choke: u16) *Voice {
        if (choke != 0) for (&e.voices) |*slot| {
            if (slot.*) |*v| if (v.choke == choke and v.stop_at == null) {
                v.stop_at = @max(at, e.frame);
            };
        };
        const slot = e.freeSlot();
        slot.* = .{ .id = id, .sound = snd, .pcm = snd.pick(vel), .at = at, .gain = gain, .pan = pan, .choke = choke };
        return &slot.*.?;
    }

    /// The pattern of a command, when it still plays.
    fn seqOf(e: *Engine, slot: u8, id: u32) ?*Seq {
        if (e.seqs[slot]) |*q| if (q.id == id) return q;
        return null;
    }

    fn retire(e: *Engine, t: *Tracks) void {
        // The ring has room for each tracks in flight: the interpreter
        // gives at most one for each command.
        if (!e.retired.push(t)) e.dropped +|= 1;
    }

    /// Ends the pattern of `slot` at `frame`, and gives back its tracks.
    fn finish(e: *Engine, slot: *?Seq, frame: u64, stopped: bool) void {
        const q = &slot.*.?;
        e.retire(q.tracks);
        if (q.next_tracks) |t| e.retire(t);
        e.post(.{ .id = q.id, .frame = frame, .stopped = stopped });
        slot.* = null;
    }

    fn setTempo(e: *Engine, q: *Seq, tick: u64, milli: u32) void {
        if (!q.map.setTempo(tick, milli)) e.dropped +|= 1;
    }

    /// Takes each step of the pattern whose grid frame is before `f1`.
    fn advance(e: *Engine, slot: *?Seq, f1: u64) void {
        @setFloatMode(.strict);
        const q = &slot.*.?;
        while (true) {
            const gf = q.map.frameAt(q.tick);
            if (gf >= f1) break;
            if (q.stop_at) |s| if (gf >= s) break;
            if (q.step == 0) {
                if (q.next_opts) |o| {
                    if (o.tpb() != q.opts.tpb() and !q.map.setBeat(q.tick, o.tpb())) e.dropped +|= 1;
                    const old = q.tracks.cycle(q.opts.barSteps());
                    q.opts = o;
                    q.opts.countin = 0;
                    q.next_opts = null;
                    if (old != q.tracks.cycle(o.barSteps())) q.cycle %= q.tracks.cycle(o.barSteps());
                }
                if (q.bar >= 1 and q.opts.loop > 0 and q.bar > q.opts.loop) return e.finish(slot, gf, false);
            }
            for (&q.bar_tempos) |*b| if (b.*) |t| if (t.bar <= q.bar) {
                e.setTempo(q, q.tick, t.milli);
                b.* = null;
            };
            if (q.next_tracks) |t| {
                e.retire(q.tracks);
                q.tracks = t;
                q.next_tracks = null;
            }
            const o = q.opts;
            const muted = o.muted(q.bar);
            const first = q.step % o.sub == 0;
            var accent = false;
            if (q.bar < 1) {
                // A count-in: the sound of the first track on each beat.
                if (first and q.tracks.tracks.len > 0) if (q.tracks.tracks[0].sound) |snd| {
                    const t = q.tracks.tracks[0];
                    accent = q.step == 0;
                    _ = e.startVoice(quiet, snd, gf, if (accent) 1 else o.accent, (if (accent) 1 else o.accent) * t.gain, t.pan, t.choke);
                };
            } else if (!muted) {
                const swing: u64 = if (q.step % 2 == 1) o.swingTicks() else 0;
                for (q.tracks.tracks) |t| {
                    const st = t.steps[q.cycle % t.steps.len];
                    const g: f32 = switch (st.kind) {
                        .rest => continue,
                        .accent => 1,
                        .hit => o.accent,
                        .gain => st.gain,
                    };
                    if (st.kind == .accent or g >= 1) accent = true;
                    const snd = t.sound orelse continue;
                    if (g <= 0) continue;
                    const at = q.map.frameAt(q.tick + swing + st.offset);
                    _ = e.startVoice(quiet, snd, at, g, g * t.gain, t.pan, t.choke);
                }
            }
            const pos: Position = .{ .bar = @intCast(q.bar), .beat = @intCast(q.step / o.sub + 1), .step = @intCast(q.step + 1), .muted = muted };
            q.now.store(pos.pack());
            q.tempo_now.store(q.map.tempoAt(q.tick), .release);
            if (first) {
                if (!e.beats.push(.{ .id = q.id, .bar = pos.bar, .beat = pos.beat, .step = pos.step, .accent = accent, .muted = muted, .frame = gf })) e.dropped +|= 1;
            }
            q.map.prune(q.tick);
            q.tick += o.stepTicks();
            if (q.bar >= 1) q.cycle = (q.cycle + 1) % q.tracks.cycle(o.barSteps());
            q.step += 1;
            if (q.step == o.barSteps()) {
                q.step = 0;
                q.bar += 1;
            }
            q.publish();
        }
        if (q.stop_at) |s| if (s < f1 or s <= e.frame) return e.finish(slot, @max(s, e.frame), true);
    }

    fn apply(e: *Engine, c: Cmd) void {
        switch (c) {
            .schedule => |q| {
                // The interpreter sends no buffer below the plays that
                // wait; the heap keeps its order in the copy.
                const n = @min(e.nwaiting, q.len);
                @memcpy(q[0..n], e.waiting[0..n]);
                const old = e.waiting;
                e.waiting = q;
                if (old.len > 0 and !e.old_schedules.push(old)) e.dropped +|= 1;
            },
            .play => |p| e.pushWaiting(.{ .id = p.id, .sound = p.sound, .at = p.at, .order = e.order, .gain = p.gain, .pan = p.pan, .choke = p.choke, .loops = p.loops }),
            .stop => |s| {
                for (&e.voices) |*slot| {
                    if (slot.*) |*v| if (v.id == s.id and v.stop_at == null) {
                        v.stop_at = @max(s.at, e.frame);
                    };
                }
                // A note that would stop at or before its start never sounds.
                var k: u32 = 0;
                while (k < e.nwaiting) {
                    const w = &e.waiting[k];
                    if (w.id == s.id and w.stop_at == null) {
                        const at = @max(s.at, e.frame);
                        if (at <= w.at) {
                            e.post(.{ .id = w.id, .frame = at, .stopped = true });
                            e.removeWaiting(k);
                            _ = e.scheduled.fetchSub(1, .release);
                            continue;
                        }
                        w.stop_at = at;
                    }
                    k += 1;
                }
            },
            .set => |s| {
                for (&e.voices) |*slot| {
                    if (slot.*) |*v| if (v.id == s.id) {
                        v.gain = s.gain;
                        v.pan = s.pan;
                    };
                }
                for (e.waiting[0..e.nwaiting]) |*w| if (w.id == s.id) {
                    w.gain = s.gain;
                    w.pan = s.pan;
                };
            },
            .free => |snd| {
                var k: u32 = 0;
                while (k < e.nwaiting) {
                    if (e.waiting[k].sound == snd) {
                        e.post(.{ .id = e.waiting[k].id, .frame = e.frame, .stopped = true });
                        e.removeWaiting(k);
                        _ = e.scheduled.fetchSub(1, .release);
                        continue;
                    }
                    k += 1;
                }
                for (&e.voices) |*slot| {
                    if (slot.*) |v| if (v.sound == snd) {
                        e.post(.{ .id = v.id, .frame = e.frame, .stopped = true });
                        slot.* = null;
                    };
                }
                // The tracks of a pattern play no more hits of the sound.
                for (&e.seqs) |*slot| if (slot.*) |*q| {
                    for (q.tracks.tracks) |*t| if (t.sound == snd) {
                        t.sound = null;
                    };
                    if (q.next_tracks) |nt| for (nt.tracks) |*t| if (t.sound == snd) {
                        t.sound = null;
                    };
                };
                // The interpreter waits for the sound before it frees it,
                // so the ring has room: one slot for each sound in flight.
                _ = e.freed.push(snd);
            },
            .pattern => |p| {
                if (e.seqs[p.slot] != null) return e.retire(p.tracks);
                var q: Seq = .{
                    .id = p.id,
                    .tracks = p.tracks,
                    .opts = p.opts,
                    .map = tempo.Map.init(e.rate, @max(p.at, e.frame), p.opts.milli, p.opts.tpb()),
                    .bar = 1 - @as(i64, p.opts.countin),
                    .tempo_now = .init(p.opts.milli),
                };
                q.now.store((Position{ .bar = @intCast(q.bar), .beat = 1, .step = 1, .muted = false }).pack());
                e.seqs[p.slot] = q;
            },
            .pattern_stop => |p| if (e.seqOf(p.slot, p.id)) |q| {
                q.stop_at = @max(p.at, e.frame);
            },
            .pattern_tracks => |p| {
                const q = e.seqOf(p.slot, p.id) orelse return e.retire(p.tracks);
                if (q.next_tracks) |t| e.retire(t);
                q.next_tracks = p.tracks;
            },
            .pattern_opts => |p| if (e.seqOf(p.slot, p.id)) |q| {
                q.next_opts = p.opts;
            },
            .tempo => |t| if (e.seqOf(t.slot, t.id)) |q| {
                switch (t.when) {
                    .now => e.setTempo(q, q.map.tickAt(e.frame), t.milli),
                    .frame => |f| e.setTempo(q, q.map.tickAt(@max(f, e.frame)), t.milli),
                    .bar, .next_bar => {
                        const bar = switch (t.when) {
                            .bar => |b| b,
                            else => if (q.step == 0) q.bar else q.bar + 1,
                        };
                        for (&q.bar_tempos) |*b| {
                            if (b.* == null) {
                                b.* = .{ .bar = bar, .milli = t.milli };
                                break;
                            }
                        } else e.dropped +|= 1;
                    },
                }
                q.tempo_now.store(q.map.tempoAt(q.map.tickAt(e.frame)), .release);
                q.publish();
            },
        }
    }

    fn pushWaiting(e: *Engine, w: Waiting) void {
        e.order += 1;
        // The interpreter counts the plays, so the heap has room.
        if (e.nwaiting == e.waiting.len) {
            e.dropped +|= 1;
            _ = e.scheduled.fetchSub(1, .release);
            return;
        }
        var k = e.nwaiting;
        e.nwaiting += 1;
        e.waiting[k] = w;
        while (k > 0) {
            const up = (k - 1) / 2;
            if (!e.waiting[k].before(e.waiting[up])) break;
            std.mem.swap(Waiting, &e.waiting[k], &e.waiting[up]);
            k = up;
        }
    }

    fn popWaiting(e: *Engine) Waiting {
        const w = e.waiting[0];
        e.removeWaiting(0);
        return w;
    }

    /// Takes the entry `k` out of the heap. The caller gives back 1 to the
    /// count of the interpreter.
    fn removeWaiting(e: *Engine, k0: u32) void {
        e.nwaiting -= 1;
        if (k0 == e.nwaiting) return;
        e.waiting[k0] = e.waiting[e.nwaiting];
        var k = k0;
        while (k > 0) {
            const up = (k - 1) / 2;
            if (!e.waiting[k].before(e.waiting[up])) break;
            std.mem.swap(Waiting, &e.waiting[k], &e.waiting[up]);
            k = up;
        }
        while (true) {
            var m = k;
            const l = 2 * k + 1;
            const r = l + 1;
            if (l < e.nwaiting and e.waiting[l].before(e.waiting[m])) m = l;
            if (r < e.nwaiting and e.waiting[r].before(e.waiting[m])) m = r;
            if (m == k) break;
            std.mem.swap(Waiting, &e.waiting[k], &e.waiting[m]);
            k = m;
        }
    }

    /// A free slot, or the slot of the voice to steal: the one of the
    /// lowest gain, and of those the oldest. Its end is an event.
    fn freeSlot(e: *Engine) *?Voice {
        var best: usize = 0;
        const n = @max(@min(e.nvoices.load(.acquire), max_voices), 1);
        for (e.voices[0..n], 0..) |*slot, k| {
            const v = slot.* orelse return slot;
            const b = e.voices[best].?;
            if (v.gain < b.gain or (v.gain == b.gain and v.at < b.at)) best = k;
        }
        const v = e.voices[best].?;
        e.post(.{ .id = v.id, .frame = e.frame, .stopped = true });
        e.voices[best] = null;
        return &e.voices[best];
    }

    /// Mixes the frames of `v` in this buffer. Gives its end event when
    /// it ends in this buffer.
    fn mix(e: *Engine, v: *Voice, out: []f32, n: u64) ?Event {
        @setFloatMode(.strict);
        const end = e.frame + n;
        if (v.at >= end) return null;
        var k: u64 = if (v.at > e.frame) v.at - e.frame else 0;
        const total = v.pcm.len / 2;
        const g = v.gain * v.sound.gain;
        // The pan law: the far side goes down in a line to 0 at -1 or 1.
        const gl = g * (if (v.pan > 0) 1 - v.pan else 1);
        const gr = g * (if (v.pan < 0) 1 + v.pan else 1);
        const pcm = v.pcm;
        while (k < n) : (k += 1) {
            if (v.pos >= total) {
                // A loop plays the sound again from its first frame.
                if (v.loops == 1 or total == 0) return .{ .id = v.id, .frame = e.frame + k, .stopped = false };
                if (v.loops > 1) v.loops -= 1;
                v.pos = 0;
            }
            var f: f32 = 1;
            if (v.stop_at) |s| if (e.frame + k >= s) {
                if (v.fading == 0) return .{ .id = v.id, .frame = e.frame + k, .stopped = true };
                f = @as(f32, @floatFromInt(v.fading)) / fade;
                v.fading -= 1;
            };
            const i: usize = @intCast(v.pos * 2);
            out[@intCast(k * 2)] += pcm[i] * gl * f;
            out[@intCast(k * 2 + 1)] += pcm[i + 1] * gr * f;
            v.pos += 1;
        }
        if (v.pos >= total and (v.loops == 1 or total == 0)) return .{ .id = v.id, .frame = end, .stopped = false };
        return null;
    }
};

test "engine: a voice starts at its frame, in the middle of a buffer" {
    var pcm = [_]f32{ 0.5, 0.5, 0.25, 0.25, 0.125, 0.125 };
    var snd: Sound = .{ .pcm = &pcm };
    var e = Engine.init(48000);
    var wbuf: [64]Waiting = undefined;
    e.waiting = &wbuf;
    try std.testing.expect(e.cmds.push(.{ .play = .{ .id = 7, .sound = &snd, .at = 5, .gain = 1, .pan = 0, .choke = 0 } }));
    var out: [16]f32 = undefined;
    e.render(&out);
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.5, 0.5, 0.25, 0.25, 0.125, 0.125 }, &out);
    // The sound ends with the buffer: its end is frame 8.
    try std.testing.expectEqual(Event{ .id = 7, .frame = 8, .stopped = false }, e.events.pop().?);
    try std.testing.expectEqual(@as(u64, 8), e.frame);
    try std.testing.expectEqual(@as(u32, 0), e.live());
}

test "engine: the pan, the gain, and a stop with its fade" {
    var pcm: [2 * 200]f32 = @splat(1);
    var snd: Sound = .{ .pcm = &pcm, .gain = 0.5 };
    var e = Engine.init(48000);
    var wbuf: [64]Waiting = undefined;
    e.waiting = &wbuf;
    _ = e.cmds.push(.{ .play = .{ .id = 1, .sound = &snd, .at = 0, .gain = 1, .pan = 0.5, .choke = 0 } });
    _ = e.cmds.push(.{ .stop = .{ .id = 1, .at = 2 } });
    var out: [2 * 100]f32 = undefined;
    e.render(&out);
    try std.testing.expectEqual(@as(f32, 0.25), out[0]);
    try std.testing.expectEqual(@as(f32, 0.5), out[1]);
    // The fade starts at frame 2 and ends after 64 frames.
    try std.testing.expectEqual(@as(f32, 0.5), out[2 * 2 + 1]);
    try std.testing.expectEqual(@as(f32, 0), out[2 * 70 + 1]);
    try std.testing.expectEqual(Event{ .id = 1, .frame = 2 + fade, .stopped = true }, e.events.pop().?);
}

test "engine: a choke group stops the other voice, and free gives the sound back" {
    var pcm: [2 * 10]f32 = @splat(1);
    var snd: Sound = .{ .pcm = &pcm };
    var e = Engine.init(48000);
    var wbuf: [64]Waiting = undefined;
    e.waiting = &wbuf;
    _ = e.cmds.push(.{ .play = .{ .id = 1, .sound = &snd, .at = 0, .gain = 1, .pan = 0, .choke = 3 } });
    _ = e.cmds.push(.{ .play = .{ .id = 2, .sound = &snd, .at = 0, .gain = 1, .pan = 0, .choke = 3 } });
    var out: [2 * 4]f32 = undefined;
    e.render(&out);
    try std.testing.expectEqual(@as(u32, 2), e.live());
    _ = e.cmds.push(.{ .free = &snd });
    e.render(&out);
    try std.testing.expectEqual(@as(u32, 0), e.live());
    try std.testing.expectEqual(&snd, e.freed.pop().?);
}

test "engine: a pattern starts its hits at the frames of its steps, and posts its beats" {
    var pcm: [2 * 4]f32 = @splat(1);
    var snd: Sound = .{ .pcm = &pcm };
    var steps = [_]Step{ .{ .kind = .accent }, .{ .kind = .hit } };
    var tracks = [_]Track{.{ .sound = &snd, .steps = &steps }};
    var t: Tracks = .{ .tracks = &tracks, .longest = 2 };
    var e = Engine.init(48000);
    var wbuf: [64]Waiting = undefined;
    e.waiting = &wbuf;
    // 2/4 at 120 BPM, from frame 100: the beats are 24,000 frames apart.
    try std.testing.expect(e.cmds.push(.{ .pattern = .{ .slot = 0, .id = 5, .tracks = &t, .opts = .{ .beats = 2, .loop = 2 }, .at = 100 } }));
    var out: [2 * 256]f32 = undefined;
    var k: u32 = 0;
    while (k < 400) : (k += 1) e.render(&out);
    const want = [_]u64{ 100, 24100, 48100, 72100 };
    for (want, 0..) |f, i| {
        const b = e.beats.pop().?;
        try std.testing.expectEqual(f, b.frame);
        try std.testing.expectEqual(i % 2 == 0, b.accent);
        try std.testing.expectEqual(@as(u16, @intCast(i % 2 + 1)), b.beat);
    }
    try std.testing.expectEqual(@as(?Beat, null), e.beats.pop());
    // -loop 2 ends the pattern at the start of bar 3, and gives back its
    // tracks.
    try std.testing.expectEqual(Event{ .id = 5, .frame = 96100, .stopped = false }, e.events.pop().?);
    try std.testing.expectEqual(&t, e.retired.pop().?);
    try std.testing.expectEqual(@as(u32, 0), e.patterns());
}

test "engine: the position of a pattern in one word" {
    const p: Position = .{ .bar = -2, .beat = 3, .step = 11, .muted = true };
    try std.testing.expectEqual(p, Position.unpack(p.pack()));
}

test "engine: a hit plays the layer of its gain, and the takes of a layer in turn" {
    var soft1 = [_]f32{ 0.1, 0.1 };
    var soft2 = [_]f32{ 0.2, 0.2 };
    var hard1 = [_]f32{ 0.7, 0.7 };
    var hard2 = [_]f32{ 0.8, 0.8, 0.8, 0.8 };
    var soft = [_][]f32{ &soft1, &soft2 };
    var hard = [_][]f32{ &hard1, &hard2 };
    var layers = [_]Layer{ .{ .top = 0.5, .takes = &soft }, .{ .top = 1, .takes = &hard } };
    var snd: Sound = .{ .pcm = &.{}, .layers = &layers };
    try std.testing.expectEqual(@as(u64, 2), snd.frames());
    // Soft hits take turns; a hard hit has its own turn.
    try std.testing.expectEqual(@as(f32, 0.1), snd.pick(0.3)[0]);
    try std.testing.expectEqual(@as(f32, 0.7), snd.pick(0.9)[0]);
    try std.testing.expectEqual(@as(f32, 0.2), snd.pick(0.5)[0]);
    try std.testing.expectEqual(@as(f32, 0.1), snd.pick(0.01)[0]);
    try std.testing.expectEqual(@as(f32, 0.8), snd.pick(1)[0]);
    try std.testing.expectEqual(@as(f32, 0.7), snd.pick(1)[0]);
    // The engine plays the take at the gain of the hit.
    var e = Engine.init(48000);
    var wbuf: [64]Waiting = undefined;
    e.waiting = &wbuf;
    _ = e.cmds.push(.{ .play = .{ .id = 1, .sound = &snd, .at = 0, .gain = 0.5, .pan = 0, .choke = 0 } });
    var out: [4]f32 = undefined;
    e.render(&out);
    try std.testing.expectEqualSlices(f32, &.{ 0.1, 0.1, 0, 0 }, &out);
}
