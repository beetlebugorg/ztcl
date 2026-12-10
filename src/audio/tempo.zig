//! The tempo map of a pattern of the audio engine
//! (docs/dev/audio-engine.md, section 3): it converts a position in
//! ticks to a frame, and a frame to a tick.
//!
//! A quarter note has 960 ticks. A beat is the note of the denominator
//! of the meter, so it has 3840 / D ticks. The map is a short list of
//! segments. Each segment starts at a tick and at the frame of that
//! tick, and has one tempo (in thousandths of a BPM) and one count of
//! ticks for each beat. In a segment, the frame of tick t is
//!
//!   frame + (t - tick) × rate × 60000 / (milli × ticks of a beat)
//!
//! in integer math of 128 bits, rounded down. Each frame comes from the
//! start of its segment, so no error adds up from one step to the next:
//! at 120 BPM and 48 kHz each beat is at an exact multiple of 24,000
//! frames, at each length of play. The math has no float, so each
//! platform gives the same frames.
//!
//! A change of tempo splits the segment that holds its tick. A change
//! of the meter splits it too, and sets the ticks of a beat in each
//! later segment. After each change the map computes the frame of each
//! later segment again from the segment before it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const ticks_per_quarter = 960;
/// The segments of one map: the one that plays and the changes that
/// wait.
pub const max_segments = 16;

pub const Segment = struct {
    tick: u64,
    frame: u64,
    /// The tempo in thousandths of a BPM.
    milli: u32,
    /// The ticks of a beat: 3840 / D for a meter N/D.
    tpb: u32,

    /// The frames of `count` ticks from the start of the segment.
    fn frames(s: Segment, rate: u32, count: u64) u64 {
        const num: u128 = @as(u128, count) * rate * 60_000;
        return @intCast(num / (@as(u128, s.milli) * s.tpb));
    }

    /// The fewest ticks from the start of the segment whose frame is at
    /// or after `d` frames from its start.
    fn ticks(s: Segment, rate: u32, d: u64) u64 {
        const num: u128 = @as(u128, d) * s.milli * s.tpb;
        const den: u128 = @as(u128, rate) * 60_000;
        return @intCast((num + den - 1) / den);
    }
};

pub const Map = struct {
    rate: u32,
    segs: [max_segments]Segment = undefined,
    n: u32 = 1,

    pub fn init(rate: u32, frame: u64, milli: u32, tpb: u32) Map {
        var m: Map = .{ .rate = rate };
        m.segs[0] = .{ .tick = 0, .frame = frame, .milli = milli, .tpb = tpb };
        return m;
    }

    /// The segment that holds `tick`: the last one that starts at or
    /// before it, or the first one.
    fn index(m: *const Map, tick: u64) usize {
        var i: usize = 0;
        while (i + 1 < m.n and m.segs[i + 1].tick <= tick) i += 1;
        return i;
    }

    pub fn frameAt(m: *const Map, tick: u64) u64 {
        const s = m.segs[m.index(tick)];
        if (tick <= s.tick) return s.frame;
        return s.frame + s.frames(m.rate, tick - s.tick);
    }

    /// The first tick whose frame is at or after `frame`.
    pub fn tickAt(m: *const Map, frame: u64) u64 {
        var i: usize = 0;
        while (i + 1 < m.n and m.segs[i + 1].frame <= frame) i += 1;
        const s = m.segs[i];
        if (frame <= s.frame) return s.tick;
        return s.tick + s.ticks(m.rate, frame - s.frame);
    }

    /// The tempo at `tick`, in thousandths of a BPM.
    pub fn tempoAt(m: *const Map, tick: u64) u32 {
        return m.segs[m.index(tick)].milli;
    }

    /// The count of segments that start after `tick`: the changes that
    /// wait.
    pub fn waiting(m: *const Map, tick: u64) u32 {
        var k: u32 = 0;
        for (m.segs[0..m.n]) |s| k += @intFromBool(s.tick > tick);
        return k;
    }

    /// The segment that starts at `tick`, made by a split when needed.
    /// Null when the map is full.
    fn split(m: *Map, tick: u64) ?usize {
        const i = m.index(tick);
        if (m.segs[i].tick == tick) return i;
        if (tick < m.segs[i].tick) return null;
        if (m.n == max_segments) return null;
        var s = m.segs[i];
        s.frame = m.frameAt(tick);
        s.tick = tick;
        var j: usize = m.n;
        while (j > i + 1) : (j -= 1) m.segs[j] = m.segs[j - 1];
        m.segs[i + 1] = s;
        m.n += 1;
        return i + 1;
    }

    fn recompute(m: *Map) void {
        var j: usize = 1;
        while (j < m.n) : (j += 1) {
            const p = m.segs[j - 1];
            m.segs[j].frame = p.frame + p.frames(m.rate, m.segs[j].tick - p.tick);
        }
    }

    /// Sets the tempo from `tick` to the next segment. False when the
    /// map is full.
    pub fn setTempo(m: *Map, tick: u64, milli: u32) bool {
        const i = m.split(tick) orelse return false;
        m.segs[i].milli = milli;
        m.recompute();
        return true;
    }

    /// Sets the ticks of a beat from `tick` on, after a change of the
    /// meter. False when the map is full.
    pub fn setBeat(m: *Map, tick: u64, tpb: u32) bool {
        const i = m.split(tick) orelse return false;
        for (m.segs[i..m.n]) |*s| s.tpb = tpb;
        m.recompute();
        return true;
    }

    /// Drops the segments that end at or before `tick`.
    pub fn prune(m: *Map, tick: u64) void {
        var k: usize = 0;
        while (k + 1 < m.n and m.segs[k + 1].tick <= tick) k += 1;
        if (k == 0) return;
        std.mem.copyForwards(Segment, m.segs[0 .. m.n - k], m.segs[k..m.n]);
        m.n -= @intCast(k);
    }
};

test "tempo: each beat at 120 BPM and 48 kHz is a multiple of 24,000 frames" {
    var m = Map.init(48000, 0, 120_000, 960);
    try std.testing.expectEqual(@as(u64, 24000), m.frameAt(960));
    // 10 minutes: 1200 beats.
    try std.testing.expectEqual(@as(u64, 1200 * 24000), m.frameAt(1200 * 960));
    try std.testing.expectEqual(@as(u64, 960), m.tickAt(24000));
    try std.testing.expectEqual(@as(u64, 961), m.tickAt(24001));
}

test "tempo: a tempo that gives no whole frame has no drift" {
    // 7/8 at 210 BPM: an eighth note is 13714.28... frames.
    var m = Map.init(48000, 0, 210_000, 480);
    try std.testing.expectEqual(@as(u64, 13714), m.frameAt(480));
    try std.testing.expectEqual(@as(u64, 48000 * 60 * 1000 / 210), m.frameAt(1000 * 480));
}

test "tempo: a change at a tick, and a change of the meter" {
    var m = Map.init(48000, 1000, 96_000, 960);
    // 96 BPM: 30,000 frames a beat. 104 BPM from beat 4.
    try std.testing.expect(m.setTempo(4 * 960, 104_000));
    try std.testing.expectEqual(@as(u64, 1000 + 4 * 30000), m.frameAt(4 * 960));
    try std.testing.expectEqual(@as(u64, 1000 + 4 * 30000 + 27692), m.frameAt(5 * 960));
    try std.testing.expectEqual(@as(u32, 104_000), m.tempoAt(10_000));
    try std.testing.expectEqual(@as(u32, 1), m.waiting(0));
    // A change of the meter to eighths at beat 6: the tempo stays.
    try std.testing.expect(m.setBeat(6 * 960, 480));
    const f6 = m.frameAt(6 * 960);
    try std.testing.expectEqual(f6 + 27692, m.frameAt(6 * 960 + 480));
    m.prune(5 * 960);
    try std.testing.expectEqual(@as(u32, 2), m.n);
    try std.testing.expectEqual(f6, m.frameAt(6 * 960));
}
