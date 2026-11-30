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
//!
//! The clock is `frame`, the count of frames that `render` gave since
//! the start. A voice starts at its frame `at`, also in the middle of a
//! buffer; a voice with `at` in the past starts at once. A stop fades the
//! voice out over `fade` frames, so a stop gives no click. The math is
//! f32 in a fixed order with strict floating point, so each platform
//! gives the same samples.
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

/// A sound in memory: interleaved stereo f32 frames at the rate of the
/// engine, from `sound.zig`.
pub const Sound = struct {
    pcm: []f32,
    gain: f32 = 1,

    pub fn frames(s: *const Sound) u64 {
        return s.pcm.len / 2;
    }
};

pub const max_voices = 64;
/// The frames of the fade of a stop.
pub const fade = 64;

pub const Cmd = union(enum) {
    play: struct { id: u32, sound: *Sound, at: u64, gain: f32, pan: f32, choke: u16 },
    stop: struct { id: u32, at: u64 },
    set: struct { id: u32, gain: f32, pan: f32 },
    /// Stop each voice of the sound now, and give it back on `freed`.
    free: *Sound,
};

pub const Event = struct { id: u32, frame: u64, stopped: bool };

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

const Voice = struct {
    id: u32,
    sound: *Sound,
    /// The frame of the engine of the first frame of the sound.
    at: u64,
    /// The next frame of the sound.
    pos: u64 = 0,
    gain: f32,
    pan: f32,
    choke: u16,
    /// The frame of the engine where the fade of a stop starts, or null.
    stop_at: ?u64 = null,
    /// The frames of the fade that are left, once it started.
    fading: u32 = fade,
};

pub const Engine = struct {
    rate: u32,
    frame: u64 = 0,
    voices: [max_voices]?Voice = @splat(null),
    cmds: Ring(Cmd, 1024) = .{},
    events: Ring(Event, 256) = .{},
    freed: Ring(*Sound, 256) = .{},
    /// The events that a full ring dropped.
    dropped: u32 = 0,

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
        for (&e.voices) |*slot| {
            if (slot.*) |*v| {
                if (e.mix(v, out, n)) |ev| {
                    if (!e.events.push(ev)) e.dropped +|= 1;
                    slot.* = null;
                }
            }
        }
        e.frame += n;
    }

    fn apply(e: *Engine, c: Cmd) void {
        switch (c) {
            .play => |p| {
                if (p.choke != 0) for (&e.voices) |*slot| {
                    if (slot.*) |*v| if (v.choke == p.choke and v.stop_at == null) {
                        v.stop_at = @max(p.at, e.frame);
                    };
                };
                const slot = e.freeSlot();
                slot.* = .{ .id = p.id, .sound = p.sound, .at = p.at, .gain = p.gain, .pan = p.pan, .choke = p.choke };
            },
            .stop => |s| for (&e.voices) |*slot| {
                if (slot.*) |*v| if (v.id == s.id and v.stop_at == null) {
                    v.stop_at = @max(s.at, e.frame);
                };
            },
            .set => |s| for (&e.voices) |*slot| {
                if (slot.*) |*v| if (v.id == s.id) {
                    v.gain = s.gain;
                    v.pan = s.pan;
                };
            },
            .free => |snd| {
                for (&e.voices) |*slot| {
                    if (slot.*) |v| if (v.sound == snd) {
                        if (!e.events.push(.{ .id = v.id, .frame = e.frame, .stopped = true })) e.dropped +|= 1;
                        slot.* = null;
                    };
                }
                // The interpreter waits for the sound before it frees it,
                // so the ring has room: one slot for each sound in flight.
                _ = e.freed.push(snd);
            },
        }
    }

    /// A free slot, or the slot of the voice to steal: the one of the
    /// lowest gain, and of those the oldest. Its end is an event.
    fn freeSlot(e: *Engine) *?Voice {
        var best: usize = 0;
        for (&e.voices, 0..) |*slot, k| {
            const v = slot.* orelse return slot;
            const b = e.voices[best].?;
            if (v.gain < b.gain or (v.gain == b.gain and v.at < b.at)) best = k;
        }
        const v = e.voices[best].?;
        if (!e.events.push(.{ .id = v.id, .frame = e.frame, .stopped = true })) e.dropped +|= 1;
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
        const total = v.sound.frames();
        const g = v.gain * v.sound.gain;
        // The pan law: the far side goes down in a line to 0 at -1 or 1.
        const gl = g * (if (v.pan > 0) 1 - v.pan else 1);
        const gr = g * (if (v.pan < 0) 1 + v.pan else 1);
        const pcm = v.sound.pcm;
        while (k < n) : (k += 1) {
            if (v.pos >= total) return .{ .id = v.id, .frame = e.frame + k, .stopped = false };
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
        if (v.pos >= total) return .{ .id = v.id, .frame = end, .stopped = false };
        return null;
    }
};

test "engine: a voice starts at its frame, in the middle of a buffer" {
    var pcm = [_]f32{ 0.5, 0.5, 0.25, 0.25, 0.125, 0.125 };
    var snd: Sound = .{ .pcm = &pcm };
    var e = Engine.init(48000);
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
