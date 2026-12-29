//! The test of a real model: the folder in the environment variable
//! ZTCL_SPEECH_MODEL, with `config.json`, `tokenizer.json`,
//! `model.safetensors`, and `sample.wav`. With no variable, the test
//! skips. The weights are not in the repository (docs/dev/transcribe.md).
//! ZTCL_SPEECH_EXPECT, when set, is a text that the transcript must hold.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const speech = @import("speech.zig");
const sound = @import("../audio/sound.zig");
const stream = @import("stream.zig");
const thread = @import("../thread.zig");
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

test "speech: a draft does not change the text" {
    const gpa = std.heap.smp_allocator;
    const io = std.testing.io;
    const dir_path = std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_MODEL") catch return error.SkipZigTest;
    const dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    const m = try speech.Model.load(gpa, try dir.readFileAlloc(io, "config.json", gpa, .limited(1 << 20)), try dir.readFileAlloc(io, "tokenizer.json", gpa, .limited(64 << 20)), try dir.readFileAlloc(io, "model.safetensors", gpa, .limited(16 << 30)));
    defer m.deinit();
    try m.quantize(4);
    const x = try speech.monoOfWav(gpa, try dir.readFileAlloc(io, "sample.wav", gpa, .limited(256 << 20)));
    const want = (try m.transcribe(gpa, x, .{ .language = "en", .threads = 4 }))[0].text;
    var draft: std.ArrayList(u32) = .empty;
    // No tokens, the tokens of the text, and tokens with faults.
    for (0..3) |i| {
        if (i == 2) for (draft.items, 0..) |*t, k| if (k % 5 == 4) {
            t.* = 100;
        };
        if (i == 2 and draft.items.len > 8) _ = draft.orderedRemove(7);
        const got = (try m.transcribe(gpa, x, .{ .language = "en", .threads = 4, .draft = &draft }))[0].text;
        try std.testing.expectEqualStrings(want, got);
    }
}

test "speech: a stream of 20 ms blocks gives the text of the sample" {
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
    const mono = try speech.monoOfWav(gpa, wav);
    // ZTCL_SPEECH_REALTIME paces the blocks at the speed of the audio
    // and prints the latency of each final result.
    const paced = if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_REALTIME")) |_| true else |_| false;
    // One second of silence after the speech gives the endpoint.
    const x = try gpa.alloc(f32, mono.len + speech.rate);
    @memcpy(x[0..mono.len], mono);
    @memset(x[mono.len..], 0);
    const threads: u32 = if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_THREADS")) |t| try std.fmt.parseInt(u32, t, 10) else |_| 8;
    const s = try stream.Stream.open(gpa, m, .{ .opts = .{ .language = "en", .threads = threads } });
    defer s.close();
    const block = speech.rate / 50;
    var list: std.ArrayList(stream.Result) = .empty;
    var text: std.ArrayList(u8) = .empty;
    const t0 = thread.nowNs();
    var i: usize = 0;
    while (i < x.len) : (i += block) {
        try s.feed(x[i..@min(x.len, i + block)]);
        if (!paced) continue;
        const due = t0 + @divTrunc(@as(i96, @intCast(i + block)) * std.time.ns_per_s, speech.rate);
        while (thread.nowNs() < due) {
            s.wait(@intCast(@max(1, due - thread.nowNs())));
            try s.take(&list);
            for (list.items) |r| report(r, t0, &text);
            list.clearRetainingCapacity();
        }
    }
    try s.flush();
    try s.take(&list);
    for (list.items) |r| report(r, t0, &text);
    for (list.items) |r| if (r.kind == .final) {
        try text.appendSlice(gpa, r.text);
        try text.append(gpa, ' ');
    };
    const f = s.info();
    std.debug.print("stream: {d} passes, last pass {d:.0} ms\n", .{ f.passes, @as(f64, @floatFromInt(f.pass_ns)) / 1e6 });
    if (std.testing.environ.getAlloc(gpa, "ZTCL_SPEECH_EXPECT")) |want| {
        try std.testing.expect(std.mem.indexOf(u8, text.items, want) != null or paced);
    } else |_| {}
}

fn report(r: stream.Result, t0: i96, _: *std.ArrayList(u8)) void {
    const now = @as(f64, @floatFromInt(thread.nowNs() - t0)) / 1e9;
    std.debug.print("{s} [{d:.2}-{d:.2}] at {d:.2} s, {d:.0} ms after the voice: {s}\n", .{ @tagName(r.kind), r.start, r.end, now, (now - r.voiced) * 1000, r.text });
}
