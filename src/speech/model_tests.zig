//! The test of a real model: the folder in the environment variable
//! ZTCL_SPEECH_MODEL, with `config.json`, `tokenizer.json`,
//! `model.safetensors`, and `sample.wav`. With no variable, the test
//! skips. The weights are not in the repository (docs/dev/transcribe.md).
//! ZTCL_SPEECH_EXPECT, when set, is a text that the transcript must hold.
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const speech = @import("speech.zig");
const sound = @import("../audio/sound.zig");
const fold = @import("fold.zig");

test "speech: a model folder gives the text of its sample" {
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const config = try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20));
    const tokenizer = try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20));
    const weights = try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30));
    const wav = try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20));
    const m = try speech.Model.load(gpa, config, tokenizer, weights);
    defer m.deinit();
    if (dir.readFileAlloc(io, "alignment_tokenizer/tokenizer.json", gpa, .limited(64 << 20))) |al| try m.setAligner(al) else |_| {}
    const stereo = try sound.fromWav(gpa, wav, speech.rate);
    const mono = try gpa.alloc(f32, stereo.len / 2);
    for (mono, 0..) |*s, i| s.* = (stereo[2 * i] + stereo[2 * i + 1]) / 2;
    var t0 = std.Io.Clock.awake.now(io);
    const segs = try m.transcribe(gpa, mono, .{ .language = "en", .threads = 8, .words = m.canTimeWords(), .fold = fold.word });
    const dt = t0.durationTo(std.Io.Clock.awake.now(io));
    _ = &t0;
    for (segs) |s| {
        std.debug.print("[{d:.2} {d:.2}] {s}\n", .{ s.start, s.end, s.text });
        for (s.words) |w| std.debug.print("  {d:.2}-{d:.2} {s}\n", .{ w.start, w.end, w.text });
        // The words are in order, inside the segment.
        var at = s.start;
        for (s.words) |w| {
            try std.testing.expect(w.start >= at and w.end >= w.start and w.end <= s.end + 0.01);
            at = w.start;
        }
    }
    const secs = @as(f64, @floatFromInt(mono.len)) / speech.rate;
    const run = @as(f64, @floatFromInt(dt.toNanoseconds())) / 1e9;
    std.debug.print("audio {d:.2} s, compute {d:.2} s, RTFx {d:.1}\n", .{ secs, run, secs / run });
    if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_EXPECT")) |want| {
        try std.testing.expect(std.mem.indexOf(u8, segs[0].text, want) != null);
    } else |_| {}
}
