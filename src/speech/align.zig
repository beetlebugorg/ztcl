//! Word times from a CTC head: the forced alignment of the labels of
//! the words on the frames of the head.
//!
//! - The labels of a word come from the BPE of the alignment tokenizer
//!   on the normalized word (`fold`, from the caller) with a leading
//!   `▁`. The blank is the id of `▁`, and it is dropped from the labels.
//! - `forced` is the Viterbi path of CTC (the rules of
//!   `torchaudio.functional.forced_align`): the states are blank, l1,
//!   blank, l2, ..., blank; a state stays, steps by one, or skips a blank
//!   between two different labels. The path starts in the first blank or
//!   the first label and ends in the last label or the last blank.
//! - Each label gets the frames of its state on the path, so one span
//!   [start, end) of frames for each label. A word starts at the start of
//!   its first label and ends at the end of its last label.
//! - When the frames are fewer than the labels plus the repeats, each
//!   frame is used two times (`processing_cohere_asr_v2.py` of
//!   `transformers`, `_align_row`).
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");

pub const Error = error{TooFewFrames} || std.mem.Allocator.Error;

/// The span of frames [start, end) of each label, on the path of the
/// best CTC alignment of `labels` over `T` frames of log-probabilities
/// `lp` (T x V, row by row).
pub fn forced(gpa: std.mem.Allocator, lp: []const f32, T: usize, V: usize, labels: []const u32, blank: u32) Error![][2]usize {
    const N = labels.len;
    const S = 2 * N + 1;
    var repeats: usize = 0;
    for (1..N) |i| {
        if (labels[i] == labels[i - 1]) repeats += 1;
    }
    if (N == 0) return gpa.alloc([2]usize, 0);
    if (T < N + repeats) return error.TooFewFrames;
    const neg = -std.math.inf(f32);
    const score = try gpa.alloc(f32, S);
    defer gpa.free(score);
    const next = try gpa.alloc(f32, S);
    defer gpa.free(next);
    // back[t * S + s]: the state at t - 1 of the best path to s at t.
    const back = try gpa.alloc(u32, T * S);
    defer gpa.free(back);
    const lab = struct {
        fn of(ls: []const u32, b: u32, s: usize) u32 {
            return if (s % 2 == 0) b else ls[s / 2];
        }
    };
    @memset(score, neg);
    score[0] = lp[lab.of(labels, blank, 0)];
    score[1] = lp[lab.of(labels, blank, 1)];
    for (1..T) |t| {
        const row = lp[t * V ..][0..V];
        for (0..S) |s| {
            var best = score[s];
            var from: usize = s;
            if (s >= 1 and score[s - 1] > best) {
                best = score[s - 1];
                from = s - 1;
            }
            if (s >= 2 and s % 2 == 1 and labels[s / 2] != labels[s / 2 - 1] and score[s - 2] > best) {
                best = score[s - 2];
                from = s - 2;
            }
            next[s] = if (best == neg) neg else best + row[lab.of(labels, blank, s)];
            back[t * S + s] = @intCast(from);
        }
        @memcpy(score, next);
    }
    var s: usize = if (score[S - 1] >= score[S - 2]) S - 1 else S - 2;
    const spans = try gpa.alloc([2]usize, N);
    for (spans) |*x| x.* = .{ std.math.maxInt(usize), 0 };
    var t = T;
    while (t > 0) {
        t -= 1;
        if (s % 2 == 1) {
            const i = s / 2;
            spans[i][0] = @min(spans[i][0], t);
            spans[i][1] = @max(spans[i][1], t + 1);
        }
        if (t > 0) s = back[t * S + s];
    }
    return spans;
}

/// Log-softmax of each row of `x` (rows x V) in place.
pub fn logSoftmax(x: []f32, V: usize) void {
    var r: usize = 0;
    while (r * V < x.len) : (r += 1) {
        const row = x[r * V ..][0..V];
        var mx = row[0];
        for (row) |v| mx = @max(mx, v);
        var sum: f64 = 0;
        for (row) |v| sum += @exp(@as(f64, v - mx));
        const l: f32 = mx + @as(f32, @floatCast(@log(sum)));
        for (row) |*v| v.* -= l;
    }
}

test "align: each label gets the frames where it is most likely" {
    const gpa = std.testing.allocator;
    // 3 symbols: blank 0, a 1, b 2. Frames: blank, a, a, blank, b.
    const hi: f32 = -0.1;
    const lo: f32 = -5;
    const lp = [_]f32{
        hi, lo, lo,
        lo, hi, lo,
        lo, hi, lo,
        hi, lo, lo,
        lo, lo, hi,
    };
    const spans = try forced(gpa, &lp, 5, 3, &.{ 1, 2 }, 0);
    defer gpa.free(spans);
    try std.testing.expectEqual([2]usize{ 1, 3 }, spans[0]);
    try std.testing.expectEqual([2]usize{ 4, 5 }, spans[1]);
    // Two equal labels need a blank between them.
    const rep = try forced(gpa, &lp, 5, 3, &.{ 1, 1 }, 0);
    defer gpa.free(rep);
    try std.testing.expect(rep[0][1] <= rep[1][0]);
    try std.testing.expectError(error.TooFewFrames, forced(gpa, &lp, 2, 3, &.{ 1, 1 }, 0));
}
